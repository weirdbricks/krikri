#!/usr/bin/env python3
"""A haproxy.org-shaped stand-in for haproxy-1.7.1.tar.gz (issue #3277).

www.haproxy.org answers a conditional GET (If-Modified-Since) with
304 Not Modified AND the resource's full Content-Length header. Python's
urllib ignores Content-Length on 304 (http.client reads no body for that
status); Crystal's HTTP::Client parsed the header as a body and raised
ArgumentError("Status 304 should not have a body"), which krikri reported
as a failed download where real ansible reported ok.

The first GET (no If-Modified-Since) serves the archive so the role's
warm-phase conditional GET has an existing dest to send If-Modified-Since
for. Started by the case's playbook as `python3 mirror.py <port> [<pid>]`,
forking itself into the background, giving up after REQUESTS requests or
LIFETIME seconds, and killed by the play's last task.
"""

import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

TAR_PATH = "/haproxy-1.7.1.tar.gz"
TAR_BODY = b"haproxy-1.7.1 (divergence case #3277 stand-in)\n"
LIFETIME = 120
REQUESTS = 50


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self, with_body):
        self.server.served += 1
        if not self.path.startswith(TAR_PATH):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if self.headers.get("If-Modified-Since"):
            self.send_response(304)
            self.send_header("Last-Modified", "Sun, 01 Jan 2017 00:00:00 GMT")
            self.send_header("Content-Length", str(len(TAR_BODY)))
            self.end_headers()
            return

        self.send_response(200)
        self.send_header("Content-Type", "application/x-gzip")
        self.send_header("Last-Modified", "Sun, 01 Jan 2017 00:00:00 GMT")
        self.send_header("Content-Length", str(len(TAR_BODY)))
        self.end_headers()
        if with_body:
            self.wfile.write(TAR_BODY)

    def do_GET(self):
        self.answer(True)

    def do_HEAD(self):
        self.answer(False)


def bind(port):
    try:
        server = HTTPServer(("127.0.0.1", port), Handler)
    except OSError:
        return None
    server.served = 0
    server.timeout = 1
    return server


def bind_within(port, seconds):
    deadline = time.time() + seconds
    while True:
        server = bind(port)
        if server or time.time() >= deadline:
            return server
        time.sleep(0.1)


def serve(port, pid_file):
    if pid_file:
        try:
            with open(pid_file, "w") as handle:
                handle.write(str(os.getpid()))
        except OSError:
            pass

    server = bind_within(port, LIFETIME)
    if server is None:
        return

    deadline = time.time() + LIFETIME
    while time.time() < deadline and server.served < REQUESTS:
        server.handle_request()
    server.server_close()
    if pid_file:
        try:
            os.unlink(pid_file)
        except OSError:
            pass


if os.fork():
    sys.exit(0)
os.setsid()
if os.fork():
    os._exit(0)
with open(os.devnull, "w") as devnull:
    for stream in (sys.stdout, sys.stderr, sys.stdin):
        os.dup2(devnull.fileno(), stream.fileno())
serve(int(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else None)
