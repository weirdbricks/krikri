#!/usr/bin/env python3
"""A Google-Cloud-Storage-shaped stand-in for the Selenium jar endpoint.

Issue #2151: http://selenium-release.storage.googleapis.com/... answers the
selenium-server-standalone-2.53.0.jar download with the literal header
`Content-Encoding: None` (the stored content-encoding, and "None" is what GCS
prints when nothing is stored). Real ansible's urllib ignores a
Content-Encoding it does not know and stores the bytes; Crystal's HTTP::Client
rejects the whole response, which krikri reported as "Request failed:
<urlopen error Unexpected end of http response>".

The rest of the wire behaviour matters too, because the case is judged under
--check: a `Last-Modified` in the past plus If-Modified-Since support is what
gives the role's second (check-mode) task the 304 real ansible turns into "ok".

Started by the case's playbook as `python3 mirror.py <port>`; it forks itself
into the background so the command task returns immediately, gives up after
REQUESTS requests or LIFETIME seconds, and prints nothing.
"""

import os
import sys
import time
from email.utils import formatdate, parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

JAR_PATH = "/2.53/selenium-server-standalone-2.53.0.jar"
JAR_BODY = b"selenium-server-standalone-2.53.0 (divergence case #2151 stand-in)\n"
LAST_MODIFIED = formatdate(time.mktime((2016, 3, 15, 17, 2, 5, 0, 0, 0)), usegmt=True)
LIFETIME = 120
REQUESTS = 50


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def not_modified(self):
        header = self.headers.get("If-Modified-Since")
        if not header:
            return False
        try:
            return parsedate_to_datetime(header) >= parsedate_to_datetime(LAST_MODIFIED)
        except (TypeError, ValueError):
            return False

    def answer(self, with_body):
        self.server.served += 1
        if not self.path.startswith(JAR_PATH):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if self.not_modified():
            self.send_response(304)
            self.send_header("Last-Modified", LAST_MODIFIED)
            self.end_headers()
            return

        self.send_response(200)
        self.send_header("Content-Type", "application/java-archive")
        self.send_header("Content-Encoding", "None")
        self.send_header("Last-Modified", LAST_MODIFIED)
        self.send_header("Content-Length", str(len(JAR_BODY)))
        self.end_headers()
        if with_body:
            self.wfile.write(JAR_BODY)

    def do_GET(self):
        self.answer(True)

    def do_HEAD(self):
        self.answer(False)


def bind(port):
    """An HTTPServer already listening on 127.0.0.1:port, or None."""
    try:
        server = HTTPServer(("127.0.0.1", port), Handler)
    except OSError:
        return None
    server.served = 0
    server.timeout = 1
    return server


def serve(port):
    server = None
    # A previous run's mirror may still be listening (it outlives its play by
    # up to LIFETIME seconds); it serves the same bytes, so just leave it.
    for _ in range(50):
        server = bind(port)
        if server:
            break
        time.sleep(0.1)
    if server is None:
        return

    deadline = time.time() + LIFETIME
    while time.time() < deadline and server.served < REQUESTS:
        server.handle_request()
    server.server_close()


if os.fork():
    sys.exit(0)
os.setsid()
if os.fork():
    os._exit(0)
with open(os.devnull, "w") as devnull:
    for stream in (sys.stdout, sys.stderr, sys.stdin):
        os.dup2(devnull.fileno(), stream.fileno())
serve(int(sys.argv[1]))
