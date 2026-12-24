#!/usr/bin/env python3
"""Sends 200 alerts at once and checks that none is lost.

The alerts go straight to the queue, because only Azure Monitor may call the
alert receiver. Twenty of them are sent twice, to check that a repeat does not
create a second incident. The result comes from the worker's logs and the queue.

Usage: load_test.py [--with-ai] < output of terraform output -json load_test
Without --with-ai, the alerts name no logs, so the model is never asked.
"""
import datetime
import json
import subprocess
import sys
import time
import uuid

ALERTS = 200
REPEATS = 20
TIMEOUT = 40 * 60

# Logs arrive a few minutes late.
RESULTS = """
ContainerLogV2
| where PodNamespace == "assistant" and ContainerName == "worker"
| extend Entry = parse_json(tostring(LogMessage))
| where Entry.event == "alert_processed" and tostring(Entry.incident) startswith "{run}-"
| project Incident = tostring(Entry.incident), Outcome = tostring(Entry.outcome),
    Seconds = todouble(Entry.seconds), PodName
"""


def make_alerts(run, context, now):
    """The alerts, and the repeats of some of them, as (message ID, body)."""
    bodies = []
    for _ in range(ALERTS):
        incident = f"{run}-{str(uuid.uuid4())[9:]}"
        bodies.append(json.dumps({
            "schemaId": "azureMonitorCommonAlertSchema",
            "data": {
                "essentials": {
                    "alertId": f"/subscriptions/test/providers/Microsoft.AlertsManagement/alerts/{incident}",
                    "alertRule": f"Load test {run}", "severity": "Sev4", "monitorCondition": "Fired",
                    "firedDateTime": now.isoformat()},
                "customProperties": context,
            },
        }))
    # A new message ID gets past the queue's own check for repeats. This is
    # what a repeat looks like that arrives after ten minutes.
    return [(str(uuid.uuid4()), body) for body in bodies + bodies[:REPEATS]]


def summarize(rows, queue):
    """Turns what is known so far into numbers.

    There is one row for each message that was finished. An alert can be stored
    by one try and finished by a later one, so any row proves that it arrived.
    """
    seconds = {}
    for row in rows:
        seconds[row["Incident"]] = min(row["Seconds"], seconds.get(row["Incident"], row["Seconds"]))
    ordered = sorted(seconds.values())
    created = [row["Incident"] for row in rows if row["Outcome"] == "created"]

    def percentile(share):
        return ordered[max(0, -(-len(ordered) * share // 100) - 1)] if ordered else 0

    return {
        "incidents": len(seconds),
        "repeats": len(rows) - len(seconds),
        "doubles": len(created) - len(set(created)),
        "workers": len({row["PodName"] for row in rows}),
        "median": percentile(50), "p95": percentile(95),
        "waiting": queue["activeMessageCount"], "dead": queue["deadLetterMessageCount"],
    }


def finished(found):
    return found["incidents"] >= ALERTS and found["repeats"] >= REPEATS and found["waiting"] == 0


def report(found, with_ai):
    passed = finished(found) and found["dead"] == 0 and found["doubles"] == 0
    lines = [
        f"## {'Passed' if passed else 'Failed'}: {found['incidents']} of {ALERTS} alerts were processed", "",
        "| Measure | Result |", "|---|---|",
        f"| AI diagnosis | {'on' if with_ai else 'off'} |",
        f"| Repeated alerts that arrived | {found['repeats']} of {REPEATS} |",
        f"| Incidents created twice | {found['doubles']} |",
        f"| Alerts still waiting | {found['waiting']} |",
        f"| Alerts set aside after ten failed tries | {found['dead']} |",
        f"| Workers that took part | {found['workers']} |",
        f"| Half of the alerts were done within | {found['median']:.0f} seconds |",
        f"| 95% of the alerts were done within | {found['p95']:.0f} seconds |",
    ]
    return passed, "\n".join(lines)


def main(arguments):
    from azure.identity import AzureCliCredential
    from azure.monitor.query import LogsQueryClient, LogsQueryStatus
    from azure.servicebus import ServiceBusClient, ServiceBusMessage

    with_ai = "--with-ai" in arguments
    target = json.load(sys.stdin)
    run = uuid.uuid4().hex[:8]
    credential = AzureCliCredential(process_timeout=60)
    logs = LogsQueryClient(credential)
    started = datetime.datetime.now(datetime.UTC)

    def queue():
        shown = subprocess.run(
            ["az", "servicebus", "queue", "show", "--ids", target["queue_id"], "--query", "countDetails", "--output", "json"],
            check=True, capture_output=True, text=True).stdout
        return json.loads(shown)

    def rows():
        found = []
        for workspace in target["workspaces"]:
            result = logs.query_workspace(workspace, RESULTS.format(run=run),
                                          timespan=(started, datetime.datetime.now(datetime.UTC)))
            if result.status != LogsQueryStatus.SUCCESS:
                raise RuntimeError(f"log query was cut short: {result.partial_error}")
            table = result.tables[0]
            found += [dict(zip(table.columns, row)) for row in table.rows]
        return found

    before = queue()
    if before["activeMessageCount"] or before["deadLetterMessageCount"]:
        print(f"The queue is not empty, so the result would be unclear: {before}")
        return 1
    # The sign-in from GitHub is only valid for a few minutes, so every service
    # is asked once now. The tokens they give last an hour.
    rows()

    context = target["context"] if with_ai else {}
    messages = [ServiceBusMessage(body, message_id=message_id, content_type="application/json")
                for message_id, body in make_alerts(run, context, started)]
    with ServiceBusClient(target["namespace"], credential) as client, client.get_queue_sender(target["queue"]) as sender:
        for first in range(0, len(messages), 50):
            sender.send_messages(messages[first:first + 50])
    print(f"Run {run}: sent {ALERTS} alerts and {REPEATS} repeats.", file=sys.stderr)

    deadline = time.monotonic() + TIMEOUT
    while True:
        found = summarize(rows(), queue())
        print(json.dumps(found), file=sys.stderr, flush=True)
        if finished(found) or time.monotonic() > deadline:
            break
        time.sleep(20)
    passed, text = report(found, with_ai)
    print(text)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
