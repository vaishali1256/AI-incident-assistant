"""The three things the runner can do to a deployment. Knows no Azure SDKs.

Kubernetes also limits the runner to the shop's namespace, so a mistake in
this file cannot reach anything else.
"""
import datetime
import json
import time

NAMESPACE = "shop"
MAX_REPLICAS = 5
REVISION = "deployment.kubernetes.io/revision"
RESTARTED = "kubectl.kubernetes.io/restartedAt"
HASH = "pod-template-hash"


class Refused(Exception):
    """The action is not allowed, or no longer makes sense."""


class Cluster:
    """Thin wrapper around the Kubernetes API that works with plain JSON."""

    def __init__(self, api):
        self.api = api

    def deployment(self, name):
        return json.loads(self.api.read_namespaced_deployment(name, NAMESPACE, _preload_content=False).data)

    def replica_sets(self, deployment):
        found = json.loads(self.api.list_namespaced_replica_set(NAMESPACE, _preload_content=False).data)["items"]
        uid = deployment["metadata"]["uid"]
        return [item for item in found
                if any(owner["uid"] == uid for owner in item["metadata"].get("ownerReferences", []))]

    def patch(self, name, body):
        # A dict is merged. A list is a series of exact JSON Patch steps.
        kind = "json-patch" if isinstance(body, list) else "strategic-merge-patch"
        self.api.patch_namespaced_deployment(
            name, NAMESPACE, body, field_manager="incident-assistant",
            _content_type=f"application/{kind}+json", _preload_content=False)


def check(action, namespace):
    """The runner trusts nobody: not the model, and not the web page either."""
    if namespace != NAMESPACE:
        raise Refused(f"The runner may not act in the namespace {namespace!r}.")
    if action["type"] not in ACTIONS:
        raise Refused(f"{action['type']!r} is not on the list of allowed actions.")
    if action["type"] == "scale_deployment" and not 1 <= action["replicas"] <= MAX_REPLICAS:
        raise Refused(f"The number of replicas must be from 1 to {MAX_REPLICAS}.")


def restart(cluster, name, action):
    now = datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds")
    cluster.patch(name, {"spec": {"template": {"metadata": {"annotations": {RESTARTED: now}}}}})
    return f"Restarted {name}."


def scale(cluster, name, action):
    cluster.patch(name, {"spec": {"replicas": action["replicas"]}})
    return f"{name} now runs {action['replicas']} replicas."


def rollback(cluster, name, action):
    """Puts back the previous version, like kubectl rollout undo."""
    deployment = cluster.deployment(name)
    history = sorted(cluster.replica_sets(deployment),
                     key=lambda item: int(item["metadata"].get("annotations", {}).get(REVISION, 0)), reverse=True)
    if len(history) < 2:
        raise Refused(f"{name} has no previous version.")
    current, previous = history[:2]
    # The current version is normally the newest. If it is older than the one
    # before it, somebody has rolled back already, and doing it again would
    # bring the broken version back.
    if current["metadata"]["creationTimestamp"] < previous["metadata"]["creationTimestamp"]:
        raise Refused(f"{name} was rolled back already.")
    template = previous["spec"]["template"]
    template["metadata"]["labels"].pop(HASH, None)
    cluster.patch(name, [
        # Stops if anything changed the deployment since it was read.
        {"op": "test", "path": "/metadata/resourceVersion", "value": deployment["metadata"]["resourceVersion"]},
        {"op": "replace", "path": "/spec/template", "value": template},
    ])
    return f"Rolled {name} back to revision {previous['metadata']['annotations'][REVISION]}."


ACTIONS = {"restart_deployment": restart, "scale_deployment": scale, "rollback_deployment": rollback}


def wait_until_ready(cluster, name, seconds=180, pause=5):
    """A change that never becomes healthy is not a success."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        deployment = cluster.deployment(name)
        status, wanted = deployment.get("status", {}), deployment["spec"]["replicas"]
        if (status.get("observedGeneration", 0) >= deployment["metadata"]["generation"]
                and status.get("replicas", 0) == status.get("updatedReplicas", 0)
                == status.get("availableReplicas", 0) == wanted):
            return
        time.sleep(pause)
    raise TimeoutError(f"{name} was changed, but its pods were not healthy after {seconds} seconds.")


def run(cluster, action, namespace, **waiting):
    check(action, namespace)
    message = ACTIONS[action["type"]](cluster, action["deployment"], action)
    wait_until_ready(cluster, action["deployment"], **waiting)
    return f"{message} All pods are healthy."
