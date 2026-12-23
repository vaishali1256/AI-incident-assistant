#!/usr/bin/env python3
"""Tests the apps without Azure. Needs the packages in apps/*/requirements.txt."""
import base64
import json
import os
import pathlib
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from unittest import mock

APPS = pathlib.Path(__file__).resolve().parent.parent / "apps"
for folder in (APPS / "shop", APPS / "worker", APPS / "intake", APPS.parent / "scripts", APPS.parent / "evals"):
    sys.path.insert(0, str(folder))
os.environ["HEARTBEAT_FILE"] = os.path.join(tempfile.mkdtemp(), "heartbeat")

import alerts
import azure.functions as func
import function_app
import azure_ai
import diagnosis
import incidents
import load_runbooks
import main as worker
import score
import server
from azure.servicebus.exceptions import ServiceBusError

MONITOR = "461e8683-5575-4561-ac7f-899cc907d62a"
GUID = "ABCDEF00-1111-2222-3333-444455556666"


def alert(condition="Fired", **essentials):
    return json.dumps({
        "schemaId": "azureMonitorCommonAlertSchema",
        "data": {
            "essentials": {
                "alertId": f"/subscriptions/s/providers/Microsoft.AlertsManagement/alerts/{GUID}",
                "alertRule": "Shop orders are failing", "severity": "Sev1", "monitorCondition": condition,
                "firedDateTime": "2026-01-01T00:00:00Z", **essentials},
            "customProperties": {"namespace": "shop"},
        },
    })


class MemoryStore:
    def __init__(self):
        self.items = {}

    def create(self, incident):
        if incident["id"] in self.items:
            raise incidents.AlreadyExists(incident["id"])
        self.items[incident["id"]] = incident

    def resolve(self, incident_id, resolved_at):
        self.items[incident_id].update(status="resolved", resolvedAt=resolved_at)

    def get(self, incident_id):
        return self.items[incident_id]

    def set_diagnosis(self, incident_id, result):
        self.items[incident_id]["diagnosis"] = result


class IncidentRules(unittest.TestCase):
    def setUp(self):
        self.store = MemoryStore()

    def handle(self, body):
        return incidents.handle(body, self.store)[1]

    def test_same_alert_twice_creates_one_incident(self):
        self.assertEqual(self.handle(alert()), "created")
        self.assertEqual(self.handle(alert()), "duplicate_ignored")
        self.assertEqual(len(self.store.items), 1)

    def test_resolved_alert_closes_the_incident(self):
        self.handle(alert())
        self.assertEqual(self.handle(alert("Resolved", resolvedDateTime="2026-01-01T00:09:00Z")), "resolved")
        incident = self.store.items[GUID.lower()]
        self.assertEqual((incident["status"], incident["resolvedAt"]), ("resolved", "2026-01-01T00:09:00Z"))
        self.assertEqual(incident["context"], {"namespace": "shop"})

    def test_late_fired_alert_does_not_reopen(self):
        self.handle(alert("Resolved"))
        self.assertEqual(self.handle(alert()), "duplicate_ignored")
        self.assertEqual(self.store.items[GUID.lower()]["status"], "resolved")

    def test_bad_messages_are_refused(self):
        for body in ("", "[]", "{}", '{"data": null}', alert("Odd"), alert(alertId=""), alert(alertId=7)):
            with self.subTest(body=body), self.assertRaises(incidents.BadAlert):
                self.handle(body)


class FakeMessage:
    message_id = "m1"
    delivery_count = 0

    def __init__(self, body):
        self.body = body

    def __str__(self):
        return self.body


class WorkerSettlesMessages(unittest.TestCase):
    def settle(self, body, store, diagnoser=lambda incident: diagnosis.unknown("test")):
        receiver = mock.Mock()
        with mock.patch.object(worker.stopping, "wait") as wait, mock.patch.object(worker, "log"):
            worker.process(receiver, FakeMessage(body), store, diagnoser)
        return [call[0] for call in receiver.method_calls], wait

    def test_good_alert_is_completed(self):
        self.assertEqual(self.settle(alert(), MemoryStore())[0], ["complete_message"])

    def test_bad_alert_goes_to_the_dead_letter_queue(self):
        self.assertEqual(self.settle("{}", MemoryStore())[0], ["dead_letter_message"])

    def test_diagnosis_resumes_after_a_failure_and_runs_once(self):
        store, broken = MemoryStore(), mock.Mock(side_effect=ConnectionError("model is down"))
        self.assertEqual(self.settle(alert(), store, broken)[0], ["abandon_message"])
        working = mock.Mock(return_value=diagnosis.unknown("test"))
        for _ in range(2):
            self.assertEqual(self.settle(alert(), store, working)[0], ["complete_message"])
        working.assert_called_once()
        self.assertIn("cause", store.items[GUID.lower()]["diagnosis"])

    def test_outage_waits_and_returns_the_alert(self):
        store = mock.Mock()
        store.create.side_effect = ConnectionError("database is down")
        calls, wait = self.settle(alert(), store)
        self.assertEqual(calls, ["abandon_message"])
        wait.assert_called_once_with(5)


PASSAGES = load_runbooks.passages()


def answer(cause="memory-leak", evidence=("E1",), passage="memory-leak-fix", action="none", deployment="", replicas=0):
    return {"summary": "s", "cause": cause, "evidence": list(evidence), "passage": passage, "confidence": "high",
            "action": {"type": action, "deployment": deployment, "replicas": replicas}, "advice": "a"}


class Diagnosis(unittest.TestCase):
    def diagnose(self, *answers, lines=({"text": "OOMKilled"},)):
        self.ask = mock.Mock(side_effect=answers)
        return diagnosis.diagnose("title", list(lines), {"shop"}, lambda text: PASSAGES, self.ask)

    def test_supported_answer_is_kept(self):
        found = self.diagnose(answer(action="restart_deployment", deployment="shop"))
        self.assertEqual((found["cause"], found["action"]["type"]), ("memory-leak", "restart_deployment"))
        self.assertEqual(found["evidence"], [{"id": "E1", "text": "OOMKilled"}])
        self.assertIn("Restarting", found["passage"]["content"])

    def test_unsupported_answers_never_reach_a_person(self):
        for bad in (answer(evidence=["E9"]), answer(evidence=[]), answer(passage="made-up"), answer(cause="aliens"),
                    answer(passage="dns-failure-fix"), {}, []):
            with self.subTest(bad=bad):
                self.assertEqual(self.diagnose(bad, bad)["cause"], "unknown")
                self.assertEqual(self.ask.call_count, 2)

    def test_a_corrected_answer_is_accepted(self):
        self.assertEqual(self.diagnose(answer(evidence=["E9"]), answer())["cause"], "memory-leak")
        self.assertIn("E9", self.ask.call_args.args[0])

    def test_refusals_are_explained(self):
        found = self.diagnose(answer(evidence=["E9"]), answer(passage="made-up"))
        self.assertIn("E9", found["refused"][0])
        self.assertIn("made-up", worker.describe({"title": "t", "status": "open", "diagnosis": found}))

    def test_search_looks_for_the_problem_and_not_for_normal_lines(self):
        lines = [{"text": f"order_placed {number}"} for number in range(20)] + [{"text": "401: authentication failed"}]
        text = diagnosis.search_text("title", lines)
        self.assertIn("401", text)
        self.assertNotIn("order_placed", text)
        self.assertIn("order_placed", diagnosis.search_text("title", lines[:20]))

    def test_forbidden_actions_are_dropped(self):
        for kind, deployment, replicas in (("delete_namespace", "shop", 0), ("restart_deployment", "other", 0),
                                           ("scale_deployment", "shop", 500), ("scale_deployment", "shop", 0)):
            found = self.diagnose(answer(action=kind, deployment=deployment, replicas=replicas))
            self.assertEqual((found["cause"], found["action"]["type"]), ("memory-leak", "none"))

    def test_no_evidence_or_a_safety_refusal_means_unknown(self):
        self.assertEqual(self.diagnose(lines=())["cause"], "unknown")
        self.ask.assert_not_called()
        self.assertEqual(self.diagnose(None)["cause"], "unknown")

    def test_description_is_readable(self):
        found = self.diagnose(answer(action="scale_deployment", deployment="shop", replicas=4))
        text = worker.describe({"title": "t", "status": "open", "diagnosis": found})
        self.assertIn("scale_deployment shop to 4", text)
        self.assertIn("E1", text)
        self.assertIn("Not diagnosed yet", worker.describe({"title": "t", "status": "open"}))


class Runbooks(unittest.TestCase):
    def test_every_cause_has_a_complete_runbook(self):
        self.assertEqual({item["cause"] for item in PASSAGES}, set(diagnosis.CAUSES))
        self.assertEqual({item["id"] for item in PASSAGES},
                         {f"{cause}-{part}" for cause in diagnosis.CAUSES for part in ("signs", "cause", "fix")})


class Evidence(unittest.TestCase):
    def test_deployments_come_from_the_pods(self):
        reader = azure_ai.Evidence.__new__(azure_ai.Evidence)
        rows = [[], [], [{"Last": "2026-01-01 00:00:00+00:00", "Text": "pod", "Controller": "shop-6c9f7d5b8"}]]
        with mock.patch.object(reader, "rows", side_effect=rows) as query:
            lines, deployments = reader.collect("w", "shop", "2026-12-23T03:34:35.2846986Z")
        self.assertEqual((len(lines), deployments), (1, {"shop"}))
        for call in query.call_args_list:
            self.assertIn('"shop"', call.args[1])
        with self.assertRaises(ValueError):
            reader.collect("w", 'x" | union *', "2026-01-01T00:00:00Z")


class Scoring(unittest.TestCase):
    def test_recorded_incidents_are_usable(self):
        recorded = score.recorded()
        self.assertEqual(len({item["id"] for item in recorded}), 20)
        self.assertEqual({item["expected"] for item in recorded}, {*diagnosis.CAUSES, "unknown"})

    def test_whole_runbooks_reach_the_model(self):
        helper = azure_ai.Assistant.__new__(azure_ai.Assistant)
        helper.ai, helper.runbooks = mock.MagicMock(), mock.Mock()
        whole = [item for item in PASSAGES if item["cause"] in ("wrong-secret", "dns-failure")]
        helper.runbooks.search.side_effect = [[{"cause": "wrong-secret"}, {"cause": "dns-failure"}], whole]
        found = [item["id"] for item in helper.search("401")]
        self.assertEqual(found[:3], ["wrong-secret-cause", "wrong-secret-fix", "wrong-secret-signs"])
        self.assertEqual(len(found), 6)
        self.assertEqual(helper.runbooks.search.call_args.kwargs["filter"],
                         "cause eq 'wrong-secret' or cause eq 'dns-failure'")

    def run_score(self, reply):
        return [score.score(item, lambda text: PASSAGES, reply(item)) for item in score.recorded()]

    def test_right_answers_pass_and_wrong_ones_fail(self):
        def right(item):
            cause = item["expected"]
            kind = item["actions"][0]
            return lambda *_: answer(cause=cause, passage=f"{cause}-fix", action=kind, deployment="shop",
                                     replicas=4 if kind == "scale_deployment" else 0)
        self.assertTrue(score.report(self.run_score(right))[0])
        self.assertFalse(score.report(self.run_score(lambda item: lambda *_: answer()))[0])

    def test_right_causes_with_wrong_actions_fail(self):
        def reply(item):
            return lambda *_: answer(cause=item["expected"], passage=f"{item['expected']}-fix")
        self.assertFalse(score.report(self.run_score(reply))[0])

    def test_one_invented_citation_fails(self):
        def reply(item):
            cause = item["expected"]
            cited = ["E99"] if item["id"] == "certificate" else ["E1"]
            return lambda *_: answer(cause=cause, passage=f"{cause}-fix", evidence=cited, deployment="shop",
                                     action=item["actions"][0], replicas=3)
        self.assertFalse(score.report(self.run_score(reply))[0])


def principal(app=MONITOR, role=alerts.ROLE, app_claim="azp"):
    claims = [{"typ": app_claim, "val": app}, {"typ": "roles", "val": role}]
    return base64.b64encode(json.dumps({"claims": claims}).encode()).decode()


class Intake(unittest.TestCase):
    def post(self, body, header=None, error=None):
        headers = {"X-MS-CLIENT-PRINCIPAL": header} if header else {}
        request = func.HttpRequest(method="POST", url="/api/alerts", headers=headers, body=body.encode())
        handler = function_app.receive_alert
        handler = getattr(handler, "_function", handler)
        handler = handler.get_user_function() if hasattr(handler, "get_user_function") else handler
        with mock.patch.dict(os.environ, ALLOWED_CALLER=MONITOR), \
                mock.patch.object(function_app, "send", side_effect=error) as send, \
                self.assertLogs(level="INFO"):
            status = handler(request).status_code
        return status, send

    def test_azure_monitor_is_accepted(self):
        for claim in ("azp", "appid"):
            status, send = self.post(alert(), principal(app_claim=claim))
            self.assertEqual(status, 202)
            self.assertEqual(send.call_args.args[1], f"{GUID.lower()}-Fired")

    def test_repeats_share_an_id_but_resolved_does_not(self):
        self.assertEqual(alerts.message_id(alert()), alerts.message_id(alert()))
        self.assertNotEqual(alerts.message_id(alert()), alerts.message_id(alert("Resolved")))

    def test_other_callers_are_refused(self):
        for header, expected in ((None, 401), ("%%%", 401), (principal(app="someone"), 403), (principal(role="x"), 403)):
            with self.subTest(header=header):
                status, send = self.post(alert(), header)
                self.assertEqual(status, expected)
                send.assert_not_called()

    def test_bad_body_is_refused(self):
        for body in ("", "[]", "{}", alert("Odd")):
            self.assertEqual(self.post(body, principal())[0], 400)

    def test_queue_outage_asks_for_a_retry(self):
        self.assertEqual(self.post(alert(), principal(), ServiceBusError("down"))[0], 503)


class Shop(unittest.TestCase):
    def test_fault_file_breaks_and_repairs_orders(self):
        fault = pathlib.Path(tempfile.mkdtemp()) / "mode"
        web = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        threading.Thread(target=web.serve_forever, daemon=True).start()
        self.addCleanup(web.server_close)
        self.addCleanup(web.shutdown)

        def call(path, data=None):
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{web.server_port}{path}", data=data) as response:
                    return response.status
            except urllib.error.HTTPError as error:
                error.close()
                return error.code

        with mock.patch.object(server, "FAULT_FILE", fault), mock.patch.object(server, "log") as log:
            self.assertEqual(call("/orders", b"{}"), 201)
            fault.write_text("errors\n")
            self.assertEqual(call("/orders", b"{}"), 503)
            self.assertEqual(log.call_args.args[0], "order_failed")
            for mode in server.FAULTS:
                fault.write_text(mode)
                self.assertEqual(call("/orders", b"{}"), 503)
            self.assertEqual(call("/healthz"), 200)
            fault.write_text("")
            self.assertEqual(call("/orders", b"{}"), 201)


if __name__ == "__main__":
    unittest.main()
