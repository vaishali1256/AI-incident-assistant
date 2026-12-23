"""Receives alerts from Azure Monitor and puts them on the queue. Nothing more:
the caller waits ten seconds at most, so the real work happens in the worker."""
import logging
import os
from functools import cache

import azure.functions as func
from azure.identity import ManagedIdentityCredential
from azure.servicebus import ServiceBusClient, ServiceBusMessage
from azure.servicebus.exceptions import ServiceBusError
from azure.core.exceptions import AzureError

import alerts

# Entra ID signs the caller in before this code runs, so no function key is needed.
app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)


@cache
def client():
    credential = ManagedIdentityCredential(client_id=os.environ["IDENTITY_CLIENT_ID"])
    return ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], credential)


def send(body, message_id):
    with client().get_queue_sender(os.environ["SERVICEBUS_QUEUE"]) as sender:
        sender.send_messages(ServiceBusMessage(body, message_id=message_id, content_type="application/json"))


@app.route(route="alerts", methods=["POST"])
def receive_alert(req: func.HttpRequest) -> func.HttpResponse:
    try:
        alerts.check_caller(req.headers.get("X-MS-CLIENT-PRINCIPAL"), os.environ["ALLOWED_CALLER"])
        body = req.get_body()
        message_id = alerts.message_id(body)
    except alerts.Refused as refused:
        logging.warning("Alert refused: %s", refused)
        return func.HttpResponse(str(refused), status_code=refused.status)
    try:
        send(body, message_id)
    except (ServiceBusError, AzureError):
        # Azure Monitor tries again after a 503.
        logging.exception("Could not queue alert %s", message_id)
        return func.HttpResponse("queue unavailable", status_code=503)
    logging.info("Queued alert %s", message_id)
    return func.HttpResponse(status_code=202)
