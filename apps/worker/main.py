"""Reads alerts from the queue, records incidents in Cosmos DB and diagnoses them.

    python main.py                run the worker
    python main.py list           show the incidents
    python main.py show ID        show the diagnosis of an incident
    python main.py explain ID     diagnose it again step by step, without saving
    python main.py replay ID      process a stored alert a second time
    python main.py diagnose ID    diagnose an incident again
"""
import datetime
import json
import os
import pathlib
import signal
import sys
import threading

from azure.cosmos import CosmosClient, exceptions
from azure.identity import WorkloadIdentityCredential
from azure.servicebus import AutoLockRenewer, ServiceBusClient

import azure_ai
import diagnosis
import incidents

HEARTBEAT = pathlib.Path(os.environ.get("HEARTBEAT_FILE", "/tmp/heartbeat"))
# How long one alert may take, including waits for the model's rate limit.
# Until then the lock on the message is renewed, so no other worker takes it.
MAX_SECONDS = 15 * 60
stopping = threading.Event()


def log(event, **fields):
    print(json.dumps({"event": event, **fields}), flush=True)


class CosmosStore:
    def __init__(self, credential):
        client = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=credential)
        self.container = client.get_database_client("assistant").get_container_client("incidents")

    def create(self, incident):
        try:
            self.container.create_item(incident)
        except exceptions.CosmosResourceExistsError as error:
            raise incidents.AlreadyExists(incident["id"]) from error

    def resolve(self, incident_id, resolved_at):
        self.container.patch_item(incident_id, partition_key=incident_id, patch_operations=[
            {"op": "set", "path": "/status", "value": "resolved"},
            {"op": "set", "path": "/resolvedAt", "value": resolved_at},
        ])

    def set_diagnosis(self, incident_id, result):
        self.container.patch_item(incident_id, partition_key=incident_id, patch_operations=[
            {"op": "set", "path": "/diagnosis", "value": result},
        ])

    def get(self, incident_id):
        try:
            return self.container.read_item(incident_id, partition_key=incident_id)
        except exceptions.CosmosResourceNotFoundError as error:
            raise incidents.NotFound(incident_id) from error

    def all(self):
        return self.container.query_items(
            "SELECT c.id, c.status, c.title, c.firedAt, c.resolvedAt, c.diagnosis.cause FROM c ORDER BY c.firedAt DESC",
            enable_cross_partition_query=True)


class Diagnoser:
    def __init__(self, credential):
        self.evidence = azure_ai.Evidence(credential)
        self.assistant = azure_ai.Assistant(credential)

    def __call__(self, incident, trace=lambda name, value: None):
        context = incident["context"]
        if not context.get("workspace") or not context.get("namespace") or not incident.get("firedAt"):
            return diagnosis.unknown("The alert does not say where to look for logs.")
        lines, deployments = self.evidence.collect(
            context["workspace"], context["namespace"], incident["firedAt"])
        return diagnosis.diagnose(
            incident["title"], lines, deployments, self.assistant.search, self.assistant.ask, trace)


def diagnose_once(incident_id, store, diagnoser):
    """Diagnoses an incident unless that is done already.

    A worker can stop between recording an incident and diagnosing it. The
    alert is then delivered again, and this picks up where it stopped.
    """
    incident = store.get(incident_id)
    if incident.get("diagnosis"):
        return
    result = diagnoser(incident)
    store.set_diagnosis(incident_id, result)
    log("incident_diagnosed", level="info", incident=incident_id, cause=result["cause"],
        confidence=result["confidence"], refused=result.get("refused", []))


def seconds_since(moment):
    return (datetime.datetime.now(datetime.UTC) - moment).total_seconds()


def process(receiver, message, store, diagnoser):
    """Settles one message: done, impossible, or try again later."""
    try:
        incident_id, outcome = incidents.handle(str(message), store)
        if outcome != "resolved":
            diagnose_once(incident_id, store, diagnoser)
    except incidents.BadAlert as error:
        receiver.dead_letter_message(message, reason="BadAlert", error_description=str(error)[:1000])
        log("alert_rejected", level="error", message=message.message_id, reason=str(error))
        return
    except Exception as error:  # Anything else, such as a service being down, may pass.
        # Waiting here stops a short outage from using up every delivery.
        delay = min(5 * 2 ** (message.delivery_count or 0), 60)
        log("alert_retry", level="error", message=message.message_id, error=repr(error), delay=delay)
        stopping.wait(delay)
        receiver.abandon_message(message)
        return
    receiver.complete_message(message)
    log("alert_processed", level="info", incident=incident_id, outcome=outcome,
        seconds=round(seconds_since(message.enqueued_time_utc), 1))


def work(credential):
    # The file proves that this process has connected, so drop an old one.
    HEARTBEAT.unlink(missing_ok=True)
    store = CosmosStore(credential)
    diagnoser = Diagnoser(credential)
    with ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], credential) as client, \
            AutoLockRenewer(max_lock_renewal_duration=MAX_SECONDS) as renewer:
        with client.get_queue_receiver(os.environ["SERVICEBUS_QUEUE"], auto_lock_renewer=renewer) as receiver:
            log("worker_started", level="info")
            while not stopping.is_set():
                HEARTBEAT.touch()
                for message in receiver.receive_messages(max_message_count=1, max_wait_time=10):
                    process(receiver, message, store, diagnoser)
    log("worker_stopped", level="info")


def print_step(name, value):
    print(f"--- {name}")
    for item in value if isinstance(value, list) else [value]:
        print(item if isinstance(item, str) else json.dumps(item, ensure_ascii=False))


def describe(incident):
    """The incident as text, for a person."""
    found = incident.get("diagnosis")
    lines = [f"{incident['title']} ({incident['status']})"]
    if not found:
        return "\n".join([*lines, "Not diagnosed yet."])
    lines += ["", found["summary"], "", f"Cause:       {found['cause']} (confidence: {found['confidence']})"]
    lines += [f"Evidence:    {item['id']} {item.get('time') or ''} {item['text']}" for item in found["evidence"]]
    if found["passage"]:
        lines.append(f"Runbook:     {found['passage']['title']} [{found['passage']['id']}]")
    lines += [f"Refused:     {reason}" for reason in found.get("refused", [])]
    action = found["action"]
    detail = f" {action['deployment']}" + (f" to {action['replicas']}" if action["replicas"] else "")
    lines.append(f"Proposed:    {action['type']}{detail if action['type'] != 'none' else ''}")
    lines.append(f"Next step:   {found['advice']}")
    return "\n".join(lines)


def main(arguments):
    credential = WorkloadIdentityCredential()
    if not arguments:
        signal.signal(signal.SIGTERM, lambda *_: stopping.set())
        work(credential)
        return 0
    store = CosmosStore(credential)
    if arguments == ["list"]:
        found = list(store.all())
        for item in found:
            print(f"{item['id']}  {item['status']:<8}  {item.get('firedAt')}  {item['title']}"
                  f"  ->  {item.get('cause') or 'not diagnosed yet'}")
        print(f"{len(found)} incident(s)")
        return 0
    if len(arguments) == 2 and arguments[0] in ("show", "replay", "diagnose", "explain"):
        try:
            stored = store.get(arguments[1])
        except incidents.NotFound:
            print(f"No incident has the ID {arguments[1]}.", file=sys.stderr)
            return 1
        if arguments[0] == "explain":
            Diagnoser(credential)(stored, trace=print_step)
            return 0
        if arguments[0] == "diagnose":
            stored["diagnosis"] = Diagnoser(credential)(stored)
            store.set_diagnosis(stored["id"], stored["diagnosis"])
        if arguments[0] != "replay":
            print(describe(stored))
            return 0
        _, outcome = incidents.handle(json.dumps(stored["alert"]), store)
        print(outcome)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
