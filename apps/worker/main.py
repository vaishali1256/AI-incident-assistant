"""Reads alerts from the queue and records incidents in Cosmos DB.

    python main.py                run the worker
    python main.py list           show the incidents
    python main.py replay ID      process a stored alert a second time
"""
import json
import os
import pathlib
import signal
import sys
import threading

from azure.cosmos import CosmosClient, exceptions
from azure.identity import WorkloadIdentityCredential
from azure.servicebus import ServiceBusClient

import incidents

HEARTBEAT = pathlib.Path(os.environ.get("HEARTBEAT_FILE", "/tmp/heartbeat"))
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

    def get(self, incident_id):
        try:
            return self.container.read_item(incident_id, partition_key=incident_id)
        except exceptions.CosmosResourceNotFoundError as error:
            raise incidents.NotFound(incident_id) from error

    def all(self):
        return self.container.query_items(
            "SELECT c.id, c.status, c.title, c.firedAt, c.resolvedAt FROM c ORDER BY c.firedAt DESC",
            enable_cross_partition_query=True)


def process(receiver, message, store):
    """Settles one message: done, impossible, or try again later."""
    try:
        incident_id, outcome = incidents.handle(str(message), store)
    except incidents.BadAlert as error:
        receiver.dead_letter_message(message, reason="BadAlert", error_description=str(error)[:1000])
        log("alert_rejected", level="error", message=message.message_id, reason=str(error))
        return
    except Exception as error:  # Anything else, such as Cosmos DB being down, may pass.
        # Waiting here stops a short outage from using up every delivery.
        # The wait must stay below the queue's two minute lock.
        delay = min(5 * 2 ** (message.delivery_count or 0), 60)
        log("alert_retry", level="error", message=message.message_id, error=repr(error), delay=delay)
        stopping.wait(delay)
        receiver.abandon_message(message)
        return
    receiver.complete_message(message)
    log("alert_processed", level="info", incident=incident_id, outcome=outcome)


def work(credential):
    # The file proves that this process has connected, so drop an old one.
    HEARTBEAT.unlink(missing_ok=True)
    store = CosmosStore(credential)
    with ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], credential) as client:
        with client.get_queue_receiver(os.environ["SERVICEBUS_QUEUE"]) as receiver:
            log("worker_started", level="info")
            while not stopping.is_set():
                HEARTBEAT.touch()
                for message in receiver.receive_messages(max_message_count=1, max_wait_time=10):
                    process(receiver, message, store)
    log("worker_stopped", level="info")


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
            print(f"{item['id']}  {item['status']:<8}  {item.get('firedAt')}  {item['title']}")
        print(f"{len(found)} incident(s)")
        return 0
    if len(arguments) == 2 and arguments[0] == "replay":
        try:
            stored = store.get(arguments[1])
        except incidents.NotFound:
            print(f"No incident has the ID {arguments[1]}.", file=sys.stderr)
            return 1
        _, outcome = incidents.handle(json.dumps(stored["alert"]), store)
        print(outcome)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
