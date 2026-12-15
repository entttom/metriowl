"""Loopback-only fixture server for MetriOwl mobile tests. No credentials, logs or mutable sessions."""

import argparse
import copy
import hashlib
import json
import re
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from examples import ROUTES, examples

RESPONSES = examples()
SCENARIOS = ("default", "empty", "no-finance", "401", "429")
# Prefer literal paths like /reviews/summary over /reviews/{id}.
PATTERNS = [
    (re.compile(re.sub(r"\{\w+\}", "[^/]+", route)), op)
    for op, route in sorted(ROUTES.items(), key=lambda item: item[1].count("{"))
]


def without_finance(operation, status, body):
    data = body["data"]
    if operation == "home_summary_get":
        data["sales"].update(amountsWithheld=True, earnings=None, goal=None)
    elif operation == "permissions_me_get":
        data["effective"].remove("sales:financial")
        data["missing"].append({"permission": "sales:financial", "reason": "role", "detail": "No financial access."})
    elif operation == "sales_goal_progress_get":
        body["data"] = dict(month=data["month"], lastDay=data["lastDay"], appId=None, amountsWithheld=True)
    elif operation == "sales_overview_get":
        # Only unit counters are retained, never amount or currency maps.
        units = {"downloads", "installs", "unitsSold", "uninstalls", "updates", "date", "complete"}
        data.update(financial=False, currencies=[], stores=[])
        data["availability"]["measures"].pop("finance", None)
        for row in [*data["kpis"].values(), *data["series"], *data["previousSeries"]]:
            for key in set(row) - units:
                del row[key]
    elif operation.startswith("sales_") or operation == "notifications_inbox_list":
        # Other sales and alert fixtures can also contain amounts in free text.
        if isinstance(data, list):
            body.update(data=[], nextCursor=None)
        else:
            return 403, {"error": "forbidden"}
    return status, body


def response(method, path, scenario):
    route = method + " " + path.partition("?")[0]
    op = next((name for pattern, name in PATTERNS if pattern.fullmatch(route)), None)
    if not op:
        return 404, {"error": "not_found"}
    if scenario not in SCENARIOS:
        return 400, {"error": "unknown_scenario"}
    if scenario == "401" and op != "meta_get":
        return 401, {"error": "unauthorized", "detail": "Sign in again."}
    if scenario == "429":
        return 429, {"error": "rate_limited", "detail": "Retry later."}
    status, original = RESPONSES[op]
    if isinstance(original, bytes):
        return status, original
    body = copy.deepcopy(original)
    data = body["data"]
    if scenario == "no-finance":
        return without_finance(op, status, body)
    if scenario == "empty":
        if isinstance(data, list):
            body["data"] = []
            if "nextCursor" in body:
                body["nextCursor"] = None
        elif op == "home_summary_get":
            for section in ("reviews", "approvals", "support"):
                for key, value in data[section].items():
                    if isinstance(value, int):
                        data[section][key] = 0
                data[section]["top"] = []
        elif op == "reviews_queue_summary":
            data["matchedCount"] = 0
            for key in ("headline", "scopeCounts"):
                data[key] = dict.fromkeys(data[key], 0)
        elif op == "support_counts_get":
            body["data"] = dict.fromkeys(data, 0)
        elif op == "notifications_inbox_summary_get":
            data.update(unread=0, unreadByClass=dict.fromkeys(data["unreadByClass"], 0))
    return status, body


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 10

    def log_message(self, *args):
        pass  # Even a failed test must not log request data.

    def handle_operation(self):
        # Consume but never retain a bounded request body before closing the socket.
        length = self.headers.get("Content-Length", "0")
        if self.headers.get("Transfer-Encoding") or not length.isdecimal() or len(length) > 8:
            self.send_error(400)
            return
        if int(length) > 12_000_000:
            self.send_error(413)
            return
        self.rfile.read(int(length))
        scenario = self.headers.get("X-MetriOwl-Scenario", self.server.scenario)
        status, result = response(self.command, self.path, scenario)
        binary = isinstance(result, bytes)
        content = result if binary else json.dumps(result, ensure_ascii=False).encode()
        etag = '"' + hashlib.sha256(content).hexdigest() + '"'
        if status == 200 and self.command == "GET" and self.headers.get("If-None-Match") == etag:
            status, content = 304, b""
        self.send_response(status)
        self.send_header("Content-Type", "image/png" if binary else "application/json; charset=utf-8")
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "private, no-cache")
        self.send_header("Vary", "X-MetriOwl-Scenario")
        if self.command == "GET" and status in (200, 304):
            self.send_header("ETag", etag)
        if status == 429:
            self.send_header("Retry-After", "30")
        if status != 304:
            self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = handle_operation


def make_server(port=8765, scenario="default"):
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.scenario = scenario
    return server


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--scenario", choices=SCENARIOS, default="default")
    parser.add_argument("--cert", help="Local test certificate chain (PEM)")
    parser.add_argument("--key", help="Local test key (PEM)")
    args = parser.parse_args()
    if bool(args.cert) != bool(args.key):
        parser.error("--cert and --key must be provided together")
    with make_server(args.port, args.scenario) as httpd:
        if args.cert:
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(args.cert, args.key)
            httpd.socket = context.wrap_socket(httpd.socket, server_side=True)
        print(f"Mobile mock: 127.0.0.1:{httpd.server_port} ({args.scenario})", flush=True)
        try:
            httpd.serve_forever()
        except KeyboardInterrupt:
            pass
