#!/usr/bin/env python3
"""Deterministic uri stub for the #2598 replay (Date/Server pinned).

Usage: uri-stub.py <port> <seconds>. Exits on its own, since the playbook
backgrounds it and must not leak a daemon.
"""
import json
import os
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def date_time_string(self, timestamp=None):
        return "Mon, 07 Dec 2026 00:00:00 GMT"

    def version_string(self):
        return "stub"

    def send_body(self, code, body=b"", content_type="text/plain", extra=None):
        self.send_response_only(code)
        self.send_header("Date", self.date_time_string())
        self.send_header("Server", "stub")
        if content_type is not None:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for name, value in extra or ():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self.dispatch()

    def do_GET(self):
        self.dispatch()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        if self.path.split("?")[0] == "/echo":
            self.send_body(200, body, "application/json")
            return
        self.dispatch()

    def dispatch(self):
        path = self.path.split("?")[0]
        if path == "/ok":
            self.send_body(200, b"ok-body")
        elif path == "/missing":
            self.send_body(404, b"missing-body")
        elif path == "/vendor":
            self.send_body(200, b'{"vendor": true}', "application/vnd.api+json")
        elif path == "/binary":
            self.send_body(200, b"\xff\xfe", "text/plain")
        elif path == "/redirect":
            self.send_body(302, b"", None, [("Location", "/echo-headers")])
        elif path == "/echo-headers":
            # Sorted so the echoed dict is byte-stable between runs.
            self.send_body(200,
                           json.dumps({k.lower(): v for k, v in self.headers.items()}, sort_keys=True).encode(),
                           "application/json")
        else:
            self.send_body(200, b"root")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


# Exits on its own: the playbook backgrounds this and must not leak a daemon.
threading.Timer(int(sys.argv[2]), lambda: os._exit(0)).start()
Server(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
