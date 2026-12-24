"""Connects the diagnosis to Azure: logs, runbook search and the AI model."""
import datetime
import json
import os
import re

import openai
from azure.identity import get_bearer_token_provider
from azure.monitor.query import LogsQueryClient, LogsQueryStatus
from azure.search.documents import SearchClient
from azure.search.documents.models import VectorizedQuery

# Similar lines are merged, so a thousand equal errors become one line of
# evidence with a count. Errors come first, because the number of lines is limited.
LOGS = """
ContainerLogV2
| where PodNamespace == "{namespace}"
| extend Text = substring(tostring(LogMessage), 0, 500)
| extend Pattern = replace_regex(Text, @"[0-9a-fA-F]{{8}}-[0-9a-fA-F-]{{27}}|\\d+", "*")
| summarize Count = count(), Last = max(TimeGenerated), Text = take_any(Text) by ContainerName, Pattern
| extend Problem = Text matches regex @"(?i)error|fail|refus|denied|timeout|exception|critical|warn"
| order by Problem desc, Count desc
| take 30
| project Last, Text = strcat("log ", ContainerName, " x", Count, ": ", Text)
"""
EVENTS = """
KubeEvents
| where Namespace == "{namespace}"
| summarize Last = max(TimeGenerated) by ObjectKind, Reason, Message = substring(Message, 0, 300)
| order by Last desc
| take 15
| project Last, Text = strcat("event ", ObjectKind, " ", Reason, ": ", Message)
"""
PODS = """
KubePodInventory
| where Namespace == "{namespace}"
| summarize arg_max(TimeGenerated, *) by Name
| order by PodCreationTimeStamp desc
| take 15
| project Last = TimeGenerated, Controller = ControllerName, Text = strcat("pod ", Name, " of ", ControllerName,
    ": status ", PodStatus, ", created ", format_datetime(PodCreationTimeStamp, "yyyy-MM-dd HH:mm"),
    ", restarts ", PodRestartCount, ", reason ", column_ifexists("ContainerStatusReason", ""),
    ", last state ", tostring(column_ifexists("ContainerLastStatus", "")))
"""


# How many runbooks the model may choose from, best matches first. A lower limit
# is cheaper, but with four, the right runbook was missing in 4 of 20 recorded
# incidents. Today this covers every runbook.
MAX_RUNBOOKS = 10


class Evidence:
    """Reads what the cluster did around the time of an alert."""

    def __init__(self, credential):
        self.client = LogsQueryClient(credential)

    def collect(self, workspace, namespace, fired_at):
        """Returns the lines of evidence and the names of the deployments seen."""
        if not re.fullmatch(r"[a-z0-9-]{1,63}", namespace):
            raise ValueError(f"not a namespace: {namespace!r}")
        fired = datetime.datetime.fromisoformat(fired_at)
        span = (fired - datetime.timedelta(minutes=15), fired + datetime.timedelta(minutes=5))
        lines, deployments = [], set()
        for query in (LOGS, EVENTS, PODS):
            for row in self.rows(workspace, query.format(namespace=namespace), span):
                lines.append({"time": str(row["Last"])[:19], "text": row["Text"]})
                if "Controller" in row and row["Controller"]:
                    # A ReplicaSet is named after its deployment, plus a hash.
                    deployments.add(row["Controller"].rsplit("-", 1)[0])
        return lines, deployments

    def rows(self, workspace, query, span):
        result = self.client.query_workspace(workspace, query, timespan=span, server_timeout=30)
        if result.status != LogsQueryStatus.SUCCESS:
            raise RuntimeError(f"log query was cut short: {result.partial_error}")
        table = result.tables[0]
        return [dict(zip(table.columns, row)) for row in table.rows]


class Assistant:
    """The runbook search and the model."""

    def __init__(self, credential, max_retries=6):
        token = get_bearer_token_provider(credential, "https://cognitiveservices.azure.com/.default")
        # The library waits and tries again when the model's rate limit is reached,
        # for as long as the service asks. During a burst of alerts this is normal.
        self.ai = openai.OpenAI(base_url=os.environ["OPENAI_ENDPOINT"], api_key=token, timeout=45, max_retries=max_retries)
        self.runbooks = SearchClient(os.environ["SEARCH_ENDPOINT"], "runbooks", credential)

    def search(self, text):
        """Finds runbooks by meaning and by exact words, and returns them whole.

        A single passage can match on its signs alone. The model also needs
        the fix from the same runbook to propose the right action. If the right
        runbook is missing, the model cannot cite it and its answer is refused.
        """
        vector = self.ai.embeddings.create(model="embeddings", input=text).data[0].embedding
        found = self.runbooks.search(
            search_text=text[:1000], top=100, select=["cause"],
            vector_queries=[VectorizedQuery(vector=vector, k_nearest_neighbors=100, fields="vector")])
        causes = list(dict.fromkeys(item["cause"] for item in found))[:MAX_RUNBOOKS]
        wanted = " or ".join(f"cause eq '{cause}'" for cause in causes)
        passages = self.runbooks.search(
            search_text="*", filter=wanted, top=100, select=["id", "cause", "title", "content"])
        return sorted(({key: item[key] for key in ("id", "cause", "title", "content")} for item in passages),
                      key=lambda item: (causes.index(item["cause"]), item["id"]))

    def ask(self, instructions, prompt, schema):
        try:
            choice = self.ai.chat.completions.create(
                model="diagnosis",
                messages=[{"role": "system", "content": instructions}, {"role": "user", "content": prompt}],
                response_format={"type": "json_schema",
                                 "json_schema": {"name": "diagnosis", "strict": True, "schema": schema}},
                max_completion_tokens=4000,
            ).choices[0]
        except openai.BadRequestError as error:
            if error.code == "content_filter":
                return None
            raise
        if choice.finish_reason == "content_filter" or choice.message.refusal:
            return None
        try:
            return json.loads(choice.message.content or "")
        except ValueError:
            return {}  # Cut off or empty. The caller refuses it and asks once more.
