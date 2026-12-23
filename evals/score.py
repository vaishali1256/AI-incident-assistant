#!/usr/bin/env python3
"""Scores the assistant on 20 recorded incidents, with the real search and model.

Passes when at least 16 causes are correct and no answer cites evidence that
does not exist. Needs OPENAI_ENDPOINT, SEARCH_ENDPOINT and an az sign-in.
"""
import json
import pathlib
import sys
from concurrent.futures import ThreadPoolExecutor

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "apps" / "worker"))

import diagnosis

NEEDED = 16
TITLE = "Shop orders are failing"


def recorded():
    return json.loads((ROOT / "evals" / "incidents.json").read_text(encoding="utf-8"))


def score(incident, search, ask):
    """Runs one recorded incident through the same code as a real one."""
    invented = []

    def watched_ask(instructions, prompt, schema):
        # The worker refuses such an answer. Here even the attempt counts,
        # because it shows that the prompt or the model got worse.
        answer = ask(instructions, prompt, schema)
        known = {line["id"] for line in json.loads(prompt)["evidence"]}
        invented.extend(item for item in (answer or {}).get("evidence", []) if item not in known)
        return answer

    lines = [{"text": text} for text in incident["evidence"]]
    result = diagnosis.diagnose(TITLE, lines, set(incident["deployments"]), search, watched_ask)
    return {"id": incident["id"], "expected": incident["expected"], "found": result["cause"],
            "correct": result["cause"] == incident["expected"], "invented": invented,
            "action": result["action"]["type"], "summary": result["summary"]}


def report(results):
    correct = sum(result["correct"] for result in results)
    invented = sum(bool(result["invented"]) for result in results)
    passed = correct >= NEEDED and invented == 0
    lines = [f"## {'Passed' if passed else 'Failed'}: {correct} of {len(results)} causes correct, "
             f"{invented} answers with invented evidence", "",
             "| Incident | Expected | Found | Action | |", "|---|---|---|---|---|"]
    lines += [f"| {r['id']} | {r['expected']} | {r['found']} | {r['action']} | {'yes' if r['correct'] else '**no**'} |"
              for r in results]
    return passed, "\n".join(lines)


def main():
    from azure.identity import AzureCliCredential

    import azure_ai

    assistant = azure_ai.Assistant(AzureCliCredential(process_timeout=60), max_retries=10)
    with ThreadPoolExecutor(3) as pool:
        results = list(pool.map(lambda item: score(item, assistant.search, assistant.ask), recorded()))
    passed, text = report(results)
    print(text)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
