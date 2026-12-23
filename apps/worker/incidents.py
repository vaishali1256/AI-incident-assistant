"""The rules that turn alerts into incidents. Knows nothing about Azure SDKs."""
import json


class BadAlert(Exception):
    """The message can never succeed, so trying it again is pointless."""


class AlreadyExists(Exception):
    """An incident with this ID is already stored."""


class NotFound(Exception):
    """No incident with this ID is stored."""


def parse(body):
    """Reads an alert in Azure Monitor's common alert schema."""
    try:
        alert = json.loads(body)
        essentials = alert["data"]["essentials"]
        # The alert ID ends in a GUID that stays the same from firing to resolved.
        incident_id = essentials["alertId"].rstrip("/").rsplit("/", 1)[-1].lower()
        condition = essentials["monitorCondition"]
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise BadAlert(f"not a common schema alert: {error!r}") from error
    if not incident_id or condition not in ("Fired", "Resolved"):
        raise BadAlert(f"unexpected alert ID or condition: {condition!r}")
    return incident_id, condition, alert


def new_incident(incident_id, condition, alert):
    essentials = alert["data"]["essentials"]
    resolved = condition == "Resolved"
    return {
        "id": incident_id,
        "status": "resolved" if resolved else "open",
        "title": essentials.get("alertRule", "unknown alert"),
        "severity": essentials.get("severity"),
        "firedAt": essentials.get("firedDateTime"),
        "resolvedAt": essentials.get("resolvedDateTime") if resolved else None,
        "context": alert["data"].get("customProperties") or {},
        "alert": alert,
    }


def handle(body, store):
    """Processes one message. Safe to repeat, and safe in any order.

    The store must refuse to create the same ID twice. That refusal, not a
    check beforehand, is what makes two workers with the same alert safe.
    """
    incident_id, condition, alert = parse(body)
    try:
        store.create(new_incident(incident_id, condition, alert))
        return incident_id, "created"
    except AlreadyExists:
        if condition == "Fired":
            return incident_id, "duplicate_ignored"
    store.resolve(incident_id, alert["data"]["essentials"].get("resolvedDateTime"))
    return incident_id, "resolved"
