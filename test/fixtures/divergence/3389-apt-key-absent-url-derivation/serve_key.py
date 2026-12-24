#!/usr/bin/env python3
"""Loopback stand-in for the apt_key url: fetch of this case.

Serves this case directory's key.gpg (a real OpenPGP public key) over
HTTP on 127.0.0.1:<port>, so the apt_key task can derive the key id from
the downloaded material without any network. Started by the case's
playbook as `python3 serve_key.py <port> [<pid file>]`; it forks itself
into the background, waits up to 60s for the port to come free (a
previous replay's server can still be draining its 120s lifetime), gives
up after REQUESTS requests or LIFETIME seconds, and prints nothing. The
play's last task kills the pid written to the pid file, so a finished
run never leaves a listener behind whose own deadline would fall in the
middle of the next run.
"""

import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

LIFETIME = 120
REQUESTS = 50
KEY_BODY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "key.gpg")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.split("?")[0] != "/key.gpg":
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        with open(KEY_BODY, "rb") as handle:
            body = handle.read()
        self.send_response(200)
        self.send_header("Content-Type", "application/pgp-keys")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def serve(port, pid_file):
    # Written before the bind, so the play's kill task also reaches a
    # server that is still waiting for a port another run's server holds.
    if pid_file:
        try:
            with open(pid_file, "w") as handle:
                handle.write(str(os.getpid()))
        except OSError:
            pass

    deadline = time.time() + 60
    server = None
    while time.time() < deadline:
        try:
            server = HTTPServer(("127.0.0.1", port), Handler)
            break
        except OSError:
            time.sleep(0.1)
    if server is None:
        return

    served = 0
    server.timeout = 1
    end = time.time() + LIFETIME
    while served < REQUESTS and time.time() < end:
        if server.handle_request():
            served += 1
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
