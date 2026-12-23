"""A small shop that can be broken on purpose. Uses only the standard library.

The file named by FAULT_FILE decides how it behaves. When the file holds one
of the names in FAULTS, every order fails. Without the file, the shop works.

SHOP_VERSION chooses the release. Release 2.0.0 contains a bug on purpose, so
that there is a bad release to roll back.
"""
import json
import os
import pathlib
import signal
import threading
import traceback
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = os.environ.get("SHOP_VERSION", "1.0.0")
FAULT_FILE = pathlib.Path(os.environ.get("FAULT_FILE", "/etc/shop-fault/mode"))

FAULTS = {
    "errors": {"reason": "payment service refused the connection", "payment_url": "https://payments.invalid"},
    "database": {"reason": "database answered 429: request rate is large", "container": "orders"},
    "secret": {"reason": "payment service answered 401: invalid api key", "key_name": "payment-api-key"},
}


def log(event, **fields):
    print(json.dumps({"event": event, **fields}), flush=True)


def fault_mode():
    try:
        return FAULT_FILE.read_text(encoding="utf-8").strip()
    except (FileNotFoundError, NotADirectoryError):
        return ""


def total(order):
    """Adds up an order. Release 2.0.0 forgot that a discount is optional."""
    price, discount = 20, None
    if VERSION == "2.0.0":
        return price - discount.amount
    return price - (discount.amount if discount else 0)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        # Stays healthy while orders fail. Restarting the pod would not help,
        # so this kind of fault needs an alert on what the customer sees.
        if self.path == "/healthz":
            self.reply(200, {"status": "ok"})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path != "/orders":
            self.reply(404, {"error": "not found"})
            return
        order = str(uuid.uuid4())
        fault = FAULTS.get(fault_mode())
        if fault:
            log("order_failed", level="error", order=order, **fault)
            self.reply(503, {"error": "the order could not be placed"})
            return
        try:
            total(order)
        except AttributeError:
            log("order_failed", level="error", order=order, version=VERSION,
                reason="unhandled exception", exception=traceback.format_exc(limit=1))
            self.reply(500, {"error": "the order could not be placed"})
            return
        log("order_placed", level="info", order=order, version=VERSION)
        self.reply(201, {"order": order})

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        """Health checks would fill the log, so only orders are logged."""


def main():
    server = ThreadingHTTPServer(("", int(os.environ.get("PORT", "8080"))), Handler)
    # shutdown() must run in another thread than serve_forever().
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    log("shop_started", level="info", version=VERSION)
    server.serve_forever()


if __name__ == "__main__":
    main()
