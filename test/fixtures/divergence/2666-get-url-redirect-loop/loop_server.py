#!/usr/bin/env python3
"""A self-redirecting stand-in endpoint for the get_url redirect-loop
case (#2666). Started by the case's playbook as
`python3 loop_server.py <port> [<pid file>]`; it forks itself into the
background so the command task returns immediately, gives up after
LIFETIME seconds, and prints nothing. The play's last task kills the pid
it wrote, so a finished run never leaves a listener behind.
"""
import os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

LIFETIME = 120

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args):
        pass
    def do_GET(self):
        self.send_response(302)
        self.send_header("Location", "/loop")
        self.send_header("Content-Length", "0")
        self.end_headers()
    do_HEAD = do_GET

def serve(port, pid_file):
    if pid_file:
        try:
            with open(pid_file, "w") as handle:
                handle.write(str(os.getpid()))
        except OSError:
            pass
    try:
        server = HTTPServer(("127.0.0.1", port), Handler)
    except OSError:
        return
    server.timeout = 1
    deadline = time.time() + LIFETIME
    while time.time() < deadline:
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
serve(int(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else None)
