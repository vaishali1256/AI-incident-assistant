"""Plays the customers: places an order every second and reports once a minute."""
import json
import os
import time
import urllib.error
import urllib.request

URL = os.environ.get("SHOP_URL", "http://shop/orders")


def place_order():
    request = urllib.request.Request(URL, data=b"{}", method="POST")
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status == 201
    except (urllib.error.URLError, OSError):
        return False


def main():
    while True:
        results = []
        for _ in range(60):
            results.append(place_order())
            time.sleep(1)
        print(json.dumps({"event": "traffic", "accepted": sum(results), "refused": results.count(False)}), flush=True)


if __name__ == "__main__":
    main()
