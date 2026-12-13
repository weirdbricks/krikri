#!/usr/bin/env python3
"""A Basic-auth-only stand-in endpoint for the get_url alias case (#2625).

Real get_url resolves `username:`/`password:` (the argument-spec aliases of
url_username/url_password) and the credentials embedded in the URL itself, so
it authenticates against this endpoint. krikri used to read only the canonical
option names and no userinfo at all, so every one of those tasks requested the
file anonymously and died on the 401.

Started by the case's playbook as `python3 auth_mirror.py <port> [<pid file>]`;
it forks itself into the background so the command task returns immediately,
gives up after LIFETIME seconds or REQUESTS requests, and prints nothing. The
play's last task kills the pid it wrote, so a finished run never leaves a
listener behind for the next replay to trip over.
"""

import base64
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

EXPECTED_AUTH = "Basic " + base64.b64encode(b"user:pass").decode()
BODY = b"kpg auth mirror body\n"
LIFETIME = 120
REQUESTS = 50


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self, with_body):
        self.server.served += 1
        if self.headers.get("Authorization") != EXPECTED_AUTH:
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="kpg"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(BODY)))
        self.end_headers()
        if with_body:
            self.wfile.write(BODY)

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
    """A listening server on 127.0.0.1:port, or None after *seconds*.

    A previous replay's mirror can still hold the port (it outlives its play by
    up to LIFETIME seconds), and binding behind it would leave this run without
    a server of its own the moment that one expires.
    """
    deadline = time.time() + seconds
    while True:
        server = bind(port)
        if server or time.time() >= deadline:
            return server
        time.sleep(0.1)


def serve(port, pid_file):
    # Written before the bind, so the play's kill task also reaches a mirror
    # still waiting for a port another run's mirror holds.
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
