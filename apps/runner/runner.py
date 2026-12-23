"""Carries out approved actions. The only app that can change the cluster.

It has no web address and takes no requests. It reads approvals from the
database, which the AI worker has no permission to write.
"""
import datetime
import json
import os
import pathlib
import signal
import threading

from azure.cosmos import CosmosClient, exceptions
from azure.identity import WorkloadIdentityCredential
from kubernetes import client as kubernetes
from kubernetes import config

import actions

HEARTBEAT = pathlib.Path(os.environ.get("HEARTBEAT_FILE", "/tmp/heartbeat"))
# An approval describes the moment it was given. Later, the fix may be wrong.
VALID_FOR = datetime.timedelta(minutes=15)
stopping = threading.Event()


def log(event, **fields):
    print(json.dumps({"event": event, **fields}), flush=True)


class Approvals:
    def __init__(self):
        cosmos = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=WorkloadIdentityCredential())
        self.container = cosmos.get_database_client("assistant").get_container_client("approvals")

    def waiting(self):
        return list(self.container.query_items(
            "SELECT * FROM c WHERE c.decision = 'approve' AND NOT IS_DEFINED(c.result)",
            enable_cross_partition_query=True))

    def claim(self, approval_id):
        """Marks an approval as started. Returns False if that happened before."""
        try:
            self.set_result(approval_id, "running", "", filter_predicate="FROM c WHERE NOT IS_DEFINED(c.result)")
            return True
        except exceptions.CosmosAccessConditionFailedError:
            return False

    def set_result(self, approval_id, status, message, **options):
        now = datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds")
        self.container.patch_item(approval_id, partition_key=approval_id, patch_operations=[
            {"op": "set", "path": "/result", "value": {"status": status, "message": message, "at": now}},
        ], **options)


def carry_out(approval, approvals, cluster, now=None):
    """Runs one approved action, at most once.

    The approval is marked before the action starts. If the runner stops in
    between, the action stays marked as running and a person has to look.
    Trying again could be worse: a second rollback brings the fault back.
    """
    if not approvals.claim(approval["id"]):
        return
    now = now or datetime.datetime.now(datetime.UTC)
    try:
        if now - datetime.datetime.fromisoformat(approval["at"]) > VALID_FOR:
            raise actions.Refused("The approval is too old. Nothing was changed.")
        message = actions.run(cluster, approval["action"], approval["namespace"])
        status = "done"
    except Exception as error:  # Whatever happened, the person who approved must hear it.
        status, message = "failed", str(error)[:500] or repr(error)
    log("action_finished", level="info" if status == "done" else "error", incident=approval["id"],
        action=approval["action"], by=approval["byId"], status=status, message=message)
    approvals.set_result(approval["id"], status, message)


def main():
    signal.signal(signal.SIGTERM, lambda *_: stopping.set())
    HEARTBEAT.unlink(missing_ok=True)
    config.load_incluster_config()
    cluster = actions.Cluster(kubernetes.AppsV1Api())
    approvals = Approvals()
    log("runner_started", level="info")
    while not stopping.is_set():
        for approval in approvals.waiting():
            carry_out(approval, approvals, cluster)
        HEARTBEAT.touch()
        stopping.wait(5)
    log("runner_stopped", level="info")


if __name__ == "__main__":
    main()
