#!/usr/bin/env python3
"""Runs the real scripts against a fake Azure. Needs no Azure account."""
import json, os, pathlib, shutil, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SCRIPTS = HERE.parent / "scripts"
TMP = pathlib.Path(tempfile.mkdtemp())
BIN = TMP / "bin"
BIN.mkdir()
for tool in ("az", "terraform", "docker", "curl"):
    shutil.copy(HERE / f"fake-{tool}", BIN / tool)
    (BIN / tool).chmod(0o755)

STATE = "rg-aia-state"
OURS = {"project": "incident-assistant"}
FAMILY = "standardDSv5Family"
failures = 0


def usage(cores, family):
    return [
        {"name": {"value": "cores"}, "limit": str(cores), "currentValue": 0},
        {"name": {"value": FAMILY}, "limit": str(family), "currentValue": 0},
    ]


def sku(*restrictions, name="Standard_D2s_v5", family=FAMILY):
    return [{"name": name, "family": family, "restrictions": list(restrictions),
             "locationInfo": [{"zones": ["3", "1", "2"]}],
             "capabilities": [{"name": "vCPUs", "value": "2"}]}]


def model(name, version, retires="2099-01-01T00:00:00Z", kind="AIServices"):
    return {"kind": kind, "model": {"name": name, "version": version, "skus": [
        {"name": "Standard", "usageName": f"OpenAI.Standard.{name}"},
        {"name": "GlobalStandard", "usageName": f"OpenAI.GlobalStandard.{name}", "deprecationDate": retires}]}}


MODELS = [model("gpt-5.4-mini", "2026-03-17"), model("gpt-5-mini", "2025-08-07", "2020-01-01T00:00:00Z"),
          model("gpt-4.1-mini", "2025-04-14"), model("text-embedding-3-small", "1"),
          model("text-embedding-3-small", "1", kind="OpenAI")]


def quota(**limits):
    limits = {"gpt-5.4-mini": 250, "gpt-5-mini": 500, "gpt-4.1-mini": 200, "text-embedding-3-small": 1000,
              **{name.replace("_", "-"): value for name, value in limits.items()}}
    return [{"name": {"value": f"OpenAI.GlobalStandard.{name}"}, "limit": limit, "currentValue": 0.0}
            for name, limit in limits.items()]


def session(**tags):
    return {**OURS, "size": "practice", "expires-at": "2099-01-01T00:00:00Z", **tags}


def world(**changes):
    d = {"groups": {}, "acct": "", "cfail": 0, "lease": "available", "vaults": [], "granted": 1,
         "skus": sku(), "usage": usage(10, 10), "states": ["Compliant"], "flex": True, "dfail": 0,
         "imported": [], "image_wait": 0, "docker": [], "anonymous": "401",
         "models": MODELS, "quota": quota()}
    d.update(changes)
    path = pathlib.Path(tempfile.mkstemp(dir=TMP, suffix=".json")[1])
    path.write_text(json.dumps(d))
    return path


def run(path, script, *args, **env):
    full = {**os.environ, "FAKE": str(path), "RETRY_SECONDS": "0", "GITHUB_REPOSITORY": "Owner/Repo",
            "GHCR_USER": "u", "GHCR_TOKEN": "t", "PATH": f"{BIN}:{os.environ['PATH']}", **env}
    r = subprocess.run([str(SCRIPTS / script), *args], env=full, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr, json.loads(path.read_text())


def check(name, ok, out=""):
    global failures
    failures += not ok
    print("PASS" if ok else "FAIL", name, "" if ok else "\n" + out)


w = world(cfail=2)
rc, o, d = run(w, "check-expiry.sh"); check("no session is not expired", rc == 0 and "expired=false" in o, o)
rc, o, d = run(w, "state-up.sh", "practice", "4"); check("up retries storage", rc == 0 and STATE in d["groups"] and d["acct"], o)
rc, o, d = run(w, "check-expiry.sh"); check("new session is not expired", "expired=false" in o, o)
rc, o, d = run(w, "state-up.sh", "demo", "4"); check("other size refused", rc == 1 and "already running" in o, o)
for hours in ("0", "05", "6", "x"):
    rc, o, d = run(w, "state-up.sh", "practice", hours); check(f"hours {hours} refused", rc == 1, o)

w = world(acct="st", lease="leased", groups={STATE: session(), "rg-aia-practice": {**OURS, "managed": "tf"}})
rc, o, d = run(w, "session-down.sh", TF_FAIL="1"); check("failed destroy keeps state", rc != 0 and STATE in d["groups"] and d["acct"], o)
rc, o, d = run(w, "check-expiry.sh"); check("failed destroy is retried hourly", "expired=true" in o, o)
d["groups"].update({"orphan": OURS, "NetworkWatcherRG": {}}); w.write_text(json.dumps(d))
rc, o, d = run(w, "session-down.sh"); check("destroy clears lock, orphan and state", rc == 0 and d["groups"] == {} and d["lease"] == "broken", o)
rc, o, d = run(w, "session-down.sh"); check("down with no session is safe", rc == 0, o)

w = world(acct="st", groups={STATE: session(), "someone-else": {}})
rc, o, d = run(w, "session-down.sh"); check("unknown group reported, kept, and state kept", rc != 0 and set(d["groups"]) == {STATE, "someone-else"} and "someone-else" in o, o)
rc, o, d = run(world(vaults=["kv-x"]), "verify-empty.sh"); check("soft-deleted vault caught", rc == 1 and "kv-x" in o, o)
rc, o, d = run(world(groups={STATE: session(**{"expires-at": ""})}), "check-expiry.sh"); check("missing expiry counts as expired", "expired=true" in o, o)

zone = {"type": "Zone", "restrictionInfo": {"zones": ["2"]}}
for name, changes, expect in (
    ("passes with enough room", {}, None),
    ("stops without the role", {"granted": 0}, "bootstrap.sh again"),
    ("stops on a low family limit", {"usage": usage(10, 4)}, "only 4 are left"),
    ("stops on a low total limit", {"usage": usage(4, 10)}, "only 4 are left"),
    ("stops on a blocked zone", {"skus": sku(zone)}, "zone 2"),
    ("stops on a blocked region", {"skus": sku({"type": "Location"})}, "not available to this subscription"),
    ("stops when Functions is not offered", {"flex": False}, "not offered in eastus2"),
    ("stops on an unknown size", {"skus": []}, "does not exist"),
):
    rc, o, d = run(world(**changes), "preflight.sh")
    check(f"preflight {name}", rc == 0 if expect is None else rc == 1 and expect in o, o)

# The first subscription this ran on: D2s_v5 blocked in every zone, with no quota.
blocked = sku({"type": "Zone", "restrictionInfo": {"zones": ["1", "2", "3"]}})
other = sku(name="Standard_D2as_v5", family="standardDASv5Family")
room = usage(10, 0) + [{"name": {"value": "standardDASv5Family"}, "limit": "10", "currentValue": 0}]
up = {STATE: session()}
w = world(groups=up, skus=blocked + other, usage=room)
rc, o, d = run(w, "pick-size.sh", "practice"); check("pick skips a blocked size", rc == 0 and o.splitlines()[0] == "Standard_D2as_v5", o)
check("pick remembers the size", d["groups"][STATE].get("node-size") == "Standard_D2as_v5")
rc, o, d = run(w, "state-up.sh", "practice", "2"); check("extending keeps the size", d["groups"][STATE].get("node-size") == "Standard_D2as_v5", o)
d["usage"] = usage(0, 0); w.write_text(json.dumps(d))
rc, o, d = run(w, "pick-size.sh", "practice"); check("a running session is not resized", rc == 0 and o.strip() == "Standard_D2as_v5", o)
w = world(groups=up, skus={"centralus": sku() + other, "eastus": blocked + other}, usage=usage(10, 10) + room[2:])
rc, o, d = run(w, "pick-size.sh", "demo"); check("demo picks a size both regions allow", rc == 0 and o.splitlines()[0] == "Standard_D2as_v5", o)
w = world(groups=up, skus={"centralus": blocked, "westus3": sku()})
rc, o, d = run(w, "pick-size.sh", "practice"); check("pick names a region that works", rc == 1 and "westus3 allows: Standard_D2s_v5" in o, o)

w = world(groups=up)
rc, o, d = run(w, "pick-models.sh", "practice"); picked = json.loads(o)
check("the best model is picked, up to the cap", picked["diagnosis"] == {"name": "gpt-5.4-mini", "version": "2026-03-17", "capacity": 100}, o)
rc, o, d = run(w, "state-up.sh", "practice", "2"); check("extending keeps the models", d["groups"][STATE].get("ai-diagnosis") == "gpt-5.4-mini|2026-03-17|100", o)
d["quota"] = []; w.write_text(json.dumps(d))
rc, o, d = run(w, "pick-models.sh", "practice"); check("a running session keeps its models", rc == 0 and json.loads(o) == picked, o)
none = quota(); none[0]["limit"] = 0
rc, o, d = run(world(groups=up, quota=none), "pick-models.sh", "practice"); check("no quota and retired models are skipped", rc == 0 and json.loads(o)["diagnosis"]["name"] == "gpt-4.1-mini", o)
none[2]["limit"] = 5
rc, o, d = run(world(groups=up, quota=none), "pick-models.sh", "practice"); check("no usable model lists the quota", rc == 1 and "text-embedding-3-small: 0" in o and "Nothing was built" in o, o)

rc, o, d = run(world(states=["Pending", "Non-Compliant", "Compliant"]), "smoke-test.sh"); check("smoke test waits for healthy apps", rc == 0 and "healthy" in o, o)
rc, o, d = run(world(states=["Non-Compliant"]), "smoke-test.sh", ATTEMPTS="2"); check("smoke test fails when apps stay broken", rc == 1 and "image pull failed" in o, o)

rc, o, d = run(world(), "app-versions.sh"); check("versions name every app", rc == 0 and set(json.loads(o)) == {"shop", "worker", "web", "runner"}, o)
rc, o, d = run(world(image_wait=2), "wait-for-images.sh"); check("waits for images", rc == 0 and "ghcr.io/owner/repo/shop:" in o, o)
rc, o, d = run(world(image_wait=9), "wait-for-images.sh", ATTEMPTS="2"); check("stops when an image never appears", rc == 1 and "Build images" in o, o)
rc, o, d = run(world(), "build-images.sh"); check("existing images are not rebuilt", rc == 0 and d["docker"] == [], o)
rc, o, d = run(world(image_wait=4), "build-images.sh"); check("missing images are built and pushed", d["docker"] == ["build", "push"] * 4, o)
rc, o, d = run(world(), "import-images.sh"); check("every app is imported", rc == 0 and len(d["imported"]) == 5, o)

rc, o, d = run(world(dfail=1), "deploy-intake.sh")
check("receiver is installed after a retry", rc == 0 and d["files"] == ["alerts.py", "function_app.py", "host.json", "requirements.txt"] and d["key_setting"] is False, o)
rc, o, d = run(world(anonymous="202"), "deploy-intake.sh", ATTEMPTS="2"); check("an open receiver fails the session", rc == 1 and "must answer 401" in o, o)

sys.exit(bool(failures))
