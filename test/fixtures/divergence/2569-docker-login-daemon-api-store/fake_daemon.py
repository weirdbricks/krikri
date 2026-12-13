# Deterministic Docker Engine API stand-in for the docker_login corpus
# case. Binds 127.0.0.1:0 (an OS-assigned port, written to the file named
# on the command line) so the case needs no fixed port, no registry and no
# docker binary; it answers /version and POST /auth exactly once each per
# login attempt and never touches anything outside the play's scratch
# directory.
import json
import os
import socketserver
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT_FILE = sys.argv[1]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/version":
            self._send(200, {"ApiVersion": "1.41", "MinAPIVersion": "1.12", "Version": "24.0.0"})
        else:
            self._send(404, {"message": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        self.rfile.read(length)
        if self.path.split("?")[0].endswith("/auth"):
            self._send(200, {"Status": "Login Succeeded", "IdentityToken": ""})
        else:
            self._send(404, {"message": "not found"})


class Server(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True


server = Server(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w") as handle:
    handle.write(str(server.server_address[1]))
server.serve_forever()
