#!/usr/bin/env python3
"""Stand-in for textbelt.com's POST /text behind its Cloudflare + fly.io front
end, for the #2429 replay.

The real endpoint answers a uri POST with the app's JSON error and TWO
Server-Timing headers - Cloudflare's own `cfCacheStatus;desc="DYNAMIC"` and
fly.io's `cfEdge;dur=..,cfOrigin;dur=0,cfWorker;dur=..` - which is what
urls.py's fetch_url joins with ", " into the registered `server_timing`.
Everything that would move between two runs is pinned here (Date, Server) so
the transcript can compare byte for byte.

Usage: textbelt-stub.py <port> <seconds>. Exits on its own, since the playbook
backgrounds it and must not leak a daemon.
"""

import json
import os
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler

PORT = int(sys.argv[1])
TTL = int(sys.argv[2])

BODY = json.dumps({
    "success": False,
    "error": "The hosted Textbelt endpoint now requires a 'key' param.",
}).encode()

SERVER_TIMING = [
    'cfCacheStatus;desc="DYNAMIC"',
    "cfEdge;dur=6,cfOrigin;dur=0,cfWorker;dur=80",
]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def version_string(self):
        return "stub"

    def date_time_string(self, timestamp=None):
        return "Mon, 07 Dec 2026 00:00:00 GMT"

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        for value in SERVER_TIMING:
            self.send_header("Server-Timing", value)
        self.send_header("Content-Length", str(len(BODY)))
        self.end_headers()
        self.wfile.write(BODY)


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


threading.Timer(TTL, lambda: os._exit(0)).start()
Server(("127.0.0.1", PORT), Handler).serve_forever()
