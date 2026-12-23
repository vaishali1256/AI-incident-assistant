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
for app in ("shop", "worker", "intake"):
    sys.path.insert(0, str(APPS / app))
os.environ["HEARTBEAT_FILE"] = os.path.join(tempfile.mkdtemp(), "heartbeat")

import alerts
import azure.functions as func
import function_app
import incidents
import main as worker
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
    def settle(self, body, store):
        receiver = mock.Mock()
        with mock.patch.object(worker.stopping, "wait") as wait, mock.patch.object(worker, "log"):
            worker.process(receiver, FakeMessage(body), store)
        return [call[0] for call in receiver.method_calls], wait

    def test_good_alert_is_completed(self):
        self.assertEqual(self.settle(alert(), MemoryStore())[0], ["complete_message"])

    def test_bad_alert_goes_to_the_dead_letter_queue(self):
        self.assertEqual(self.settle("{}", MemoryStore())[0], ["dead_letter_message"])

    def test_outage_waits_and_returns_the_alert(self):
        store = mock.Mock()
        store.create.side_effect = ConnectionError("database is down")
        calls, wait = self.settle(alert(), store)
        self.assertEqual(calls, ["abandon_message"])
        wait.assert_called_once_with(5)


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
            self.assertEqual(call("/healthz"), 200)
            fault.write_text("")
            self.assertEqual(call("/orders", b"{}"), 201)


if __name__ == "__main__":
    unittest.main()
