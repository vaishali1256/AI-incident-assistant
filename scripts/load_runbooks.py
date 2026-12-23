#!/usr/bin/env python3
"""Loads runbooks/ into AI Search, so the assistant can search them by meaning.

Uses only the standard library and the az sign-in.
Usage: load_runbooks.py <openai endpoint> <search endpoint>
"""
import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.request

RUNBOOKS = pathlib.Path(__file__).resolve().parent.parent / "runbooks"
API = "api-version=2024-07-01"
DIMENSIONS = 1536
MODEL = "https://cognitiveservices.azure.com"
SEARCH = "https://search.azure.com"

INDEX = {
    "name": "runbooks",
    "fields": [
        {"name": "id", "type": "Edm.String", "key": True},
        {"name": "cause", "type": "Edm.String", "filterable": True, "searchable": False},
        {"name": "title", "type": "Edm.String", "searchable": True},
        {"name": "content", "type": "Edm.String", "searchable": True, "analyzer": "en.microsoft"},
        {"name": "vector", "type": "Collection(Edm.Single)", "searchable": True, "retrievable": False,
         "dimensions": DIMENSIONS, "vectorSearchProfile": "default"},
    ],
    "vectorSearch": {
        "algorithms": [{"name": "hnsw", "kind": "hnsw", "hnswParameters": {"metric": "cosine"}}],
        "profiles": [{"name": "default", "algorithm": "hnsw"}],
    },
}


def passages(folder=RUNBOOKS):
    """Splits each runbook into one passage for each heading."""
    found = []
    for path in sorted(folder.glob("*.md")):
        title, *sections = path.read_text(encoding="utf-8").split("\n## ")
        title = title.removeprefix("# ").strip()
        for section in sections:
            heading, _, content = section.partition("\n")
            found.append({"id": f"{path.stem}-{heading.strip().lower()}", "cause": path.stem,
                          "title": f"{title}: {heading.strip()}", "content": content.strip()})
    return found


def token(resource):
    return subprocess.run(
        ["az", "account", "get-access-token", "--resource", resource, "--query", "accessToken", "--output", "tsv"],
        check=True, capture_output=True, text=True).stdout.strip()


def send(method, url, resource, body, wait=20, attempts=30):
    """A role given a moment ago can take minutes to work, so keep trying."""
    for attempt in range(1, attempts + 1):
        request = urllib.request.Request(url, json.dumps(body).encode(), method=method, headers={
            "Authorization": f"Bearer {token(resource)}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.loads(response.read() or "{}")
        except urllib.error.HTTPError as error:
            detail = error.read().decode(errors="replace")[:500]
            if error.code not in (401, 403, 404, 429, 500, 503) or attempt == attempts:
                sys.exit(f"ERROR: {method} {url} answered {error.code}: {detail}")
            print(f"Not ready yet: {error.code} (attempt {attempt})", file=sys.stderr)
        except urllib.error.URLError as error:
            if attempt == attempts:
                sys.exit(f"ERROR: could not reach {url}: {error.reason}")
            print(f"Not reachable yet (attempt {attempt})", file=sys.stderr)
        time.sleep(float(os.environ.get("RETRY_SECONDS", wait)))


def main(openai_endpoint, search_endpoint):
    # GitHub's sign-in proof lasts five minutes. Asking for both tokens now
    # means a long wait below cannot outlive it. az keeps them for later calls.
    token(MODEL)
    token(SEARCH)

    items = passages()
    answer = send("POST", f"{openai_endpoint.rstrip('/')}/embeddings", MODEL,
                  {"model": "embeddings", "input": [f"{item['title']}\n{item['content']}" for item in items]})
    for item, result in zip(items, answer["data"], strict=True):
        item["vector"] = result["embedding"]

    index = f"{search_endpoint.rstrip('/')}/indexes/runbooks"
    send("PUT", f"{index}?{API}", SEARCH, INDEX)
    result = send("POST", f"{index}/docs/index?{API}", SEARCH,
                  {"value": [{"@search.action": "mergeOrUpload", **item} for item in items]})
    failed = [item["key"] for item in result["value"] if not item["status"]]
    if failed:
        sys.exit(f"ERROR: these passages were not stored: {failed}")
    print(f"- {len(items)} runbook passages are searchable")


if __name__ == "__main__":
    main(*sys.argv[1:])
