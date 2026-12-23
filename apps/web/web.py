"""The approval page. Shows incidents, and records who approved or rejected a fix.

This app cannot change the cluster. It only writes down a decision. The
runner, which has no web address, carries it out.
"""
import datetime
import os
import pathlib
from functools import cache
from typing import Annotated

import jwt
from azure.cosmos import CosmosClient, exceptions
from azure.identity import WorkloadIdentityCredential
from fastapi import Depends, FastAPI, Header, HTTPException
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

APPROVER = "Approver"
VIEWER = "Viewer"
SECURITY_HEADERS = {
    # The page may load its own files and talk to itself and Entra ID. Nothing else.
    "Content-Security-Policy": "default-src 'self'; connect-src 'self' https://login.microsoftonline.com; "
                               "frame-src https://login.microsoftonline.com; object-src 'none'; "
                               "base-uri 'none'; frame-ancestors 'none'",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Cache-Control": "no-store",
}

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def add_headers(request, call_next):
    response = await call_next(request)
    response.headers.update(SECURITY_HEADERS)
    return response


# --- Who is calling ---

@cache
def signing_keys():
    return jwt.PyJWKClient(f"https://login.microsoftonline.com/{os.environ['TENANT_ID']}/discovery/v2.0/keys")


def read_token(token):
    """Checks that Entra ID issued this token, for this app, in this tenant."""
    return jwt.decode(
        token, signing_keys().get_signing_key_from_jwt(token).key, algorithms=["RS256"],
        audience=os.environ["WEB_CLIENT_ID"],
        issuer=f"https://login.microsoftonline.com/{os.environ['TENANT_ID']}/v2.0",
        options={"require": ["exp", "iss", "aud", "oid"]})


def signed_in(authorization: Annotated[str, Header()] = ""):
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer":
        raise HTTPException(401, "Sign in first.")
    try:
        user = read_token(token)
    except jwt.PyJWTError as error:
        raise HTTPException(401, "The sign-in is not valid.") from error
    if not {APPROVER, VIEWER} & set(user.get("roles", [])):
        raise HTTPException(403, "You have no role in this app.")
    return user


def approver(user: Annotated[dict, Depends(signed_in)]):
    if APPROVER not in user["roles"]:
        raise HTTPException(403, "Only an approver can decide.")
    return user


# --- Records ---

class Store:
    def __init__(self):
        client = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=WorkloadIdentityCredential())
        database = client.get_database_client("assistant")
        self.incidents = database.get_container_client("incidents")
        self.approvals = database.get_container_client("approvals")

    def recent(self):
        return list(self.incidents.query_items(
            "SELECT TOP 50 c.id, c.title, c.status, c.firedAt, c.diagnosis.cause, "
            "c.diagnosis.action.type AS action FROM c ORDER BY c.firedAt DESC",
            enable_cross_partition_query=True))

    def incident(self, incident_id):
        return self.read(self.incidents, incident_id)

    def approval(self, incident_id):
        return self.read(self.approvals, incident_id)

    @staticmethod
    def read(container, item_id):
        try:
            return container.read_item(item_id, partition_key=item_id)
        except exceptions.CosmosResourceNotFoundError:
            return None

    def decide(self, approval):
        """Returns False if somebody has decided already."""
        try:
            self.approvals.create_item(approval)
            return True
        except exceptions.CosmosResourceExistsError:
            return False


@cache
def store():
    return Store()


Records = Annotated[Store, Depends(store)]


# --- Pages ---

class Decision(BaseModel):
    decision: str
    action: dict  # What the person saw on the page.


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/api/config")
def config():
    """What the browser needs to start a sign-in. None of it is secret."""
    return {"tenant": os.environ["TENANT_ID"], "client": os.environ["WEB_CLIENT_ID"]}


@app.get("/api/incidents")
def incidents(records: Records, user: Annotated[dict, Depends(signed_in)]):
    return {"incidents": records.recent(), "can_approve": APPROVER in user["roles"]}


@app.get("/api/incidents/{incident_id}")
def incident(incident_id: str, records: Records, user: Annotated[dict, Depends(signed_in)]):
    found = records.incident(incident_id)
    if not found:
        raise HTTPException(404, "There is no such incident.")
    return {key: found.get(key) for key in ("id", "title", "status", "firedAt", "resolvedAt", "context", "diagnosis")} | {
        "approval": records.approval(incident_id)}


@app.post("/api/incidents/{incident_id}/decision", status_code=201)
def decide(incident_id: str, body: Decision, records: Records, user: Annotated[dict, Depends(approver)]):
    if body.decision not in ("approve", "reject"):
        raise HTTPException(400, "Choose approve or reject.")
    found = records.incident(incident_id)
    action = ((found or {}).get("diagnosis") or {}).get("action")
    if not action or action["type"] == "none":
        raise HTTPException(409, "This incident has no action to decide on.")
    # The proposal can change if the incident is diagnosed again. A person must
    # only ever approve what was on their screen.
    if body.action != action:
        raise HTTPException(409, "The proposal has changed. Read it again before you decide.")
    approval = {
        "id": incident_id, "decision": body.decision, "action": action,
        "namespace": found["context"].get("namespace"),
        "by": user.get("preferred_username") or user["oid"], "byId": user["oid"],
        "at": datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds"),
    }
    if not records.decide(approval):
        raise HTTPException(409, "Somebody has decided already.")
    return approval


# Last, so that it does not hide the addresses above.
app.mount("/", StaticFiles(directory=pathlib.Path(__file__).parent / "static", html=True))
