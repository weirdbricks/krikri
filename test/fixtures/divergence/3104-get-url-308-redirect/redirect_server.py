#!/usr/bin/env python3
"""A 308-redirecting stand-in endpoint for the get_url 308 case (#3104).
Started by the case's playbook as
`python3 redirect_server.py <port> [<pid file>]`; it forks itself into the
background so the command task returns immediately, gives up after
LIFETIME seconds, and prints nothing. The play's last task kills the pid
it wrote, so a finished run never leaves a listener behind.
"""
import os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

LIFETIME = 120
PAGE = b"Vagrant 2.4.1\n"

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args):
        pass
    def do_GET(self):
        if self.path == "/downloads.html":
            self.send_response(308)
            self.send_header("Location", "/page.html")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif self.path == "/page.html":
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(PAGE)))
            self.end_headers()
            self.wfile.write(PAGE)
        else:
            self.send_response(404)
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
