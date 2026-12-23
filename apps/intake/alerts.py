"""Checks who is calling and what they sent. Knows nothing about Azure SDKs."""
import base64
import json

ROLE = "ActionGroupsSecureWebhook"


class Refused(Exception):
    def __init__(self, status, reason):
        super().__init__(reason)
        self.status = status


def check_caller(header, allowed_app):
    """The platform verifies the token and puts its claims in this header.

    Azure removes any copy of the header that a caller sends. This second
    check means that a mistake in the platform's sign-in settings does not open the door.
    """
    try:
        claims = json.loads(base64.b64decode(header or "", validate=True))["claims"]
        values = {(claim["typ"].rsplit("/", 1)[-1], claim["val"]) for claim in claims}
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise Refused(401, "no signed-in caller") from error
    # Version 2 tokens name the calling app in azp, version 1 tokens in appid.
    is_monitor = ("azp", allowed_app) in values or ("appid", allowed_app) in values
    has_role = ("roles", ROLE) in values or ("role", ROLE) in values
    if not (is_monitor and has_role):
        raise Refused(403, "caller is not Azure Monitor")


def message_id(body):
    """One ID for each alert and condition, so the queue can drop repeats."""
    try:
        alert = json.loads(body)
        essentials = alert["data"]["essentials"]
        known = alert["schemaId"] == "azureMonitorCommonAlertSchema"
        guid = essentials["alertId"].rstrip("/").rsplit("/", 1)[-1].lower()
        condition = essentials["monitorCondition"]
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise Refused(400, "not a common schema alert") from error
    if not known or not guid or condition not in ("Fired", "Resolved"):
        raise Refused(400, "not a common schema alert")
    return f"{guid}-{condition}"[:128]
