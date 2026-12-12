#!/usr/bin/env python3
"""A TLS server for the get_certificate result-shape case (#2603).

Serves one fixed certificate/key pair over TLS on 127.0.0.1:<port>, so
`community.crypto.get_certificate` has a real endpoint to fetch from without
leaving the machine. Started by the case's playbook as
`python3 tls_server.py <port> <cert> <key> [<pid>]`; it forks into the
background so the command task returns immediately, gives up after LIFETIME
seconds or CONNECTIONS connections, and prints nothing. The play's last task
kills the pid it wrote, so a finished replay never leaves a listener behind.

Every connection is handled (and its errors swallowed) because krikri's
plugin opens a plain TCP connection before the TLS one.
"""

import os
import socket
import ssl
import sys
import time

LIFETIME = 120
CONNECTIONS = 50


def bind_within(port, seconds):
    """A listening server on 127.0.0.1:port, or None after *seconds*.

    A previous replay's server can still hold the port (it outlives its play
    by up to LIFETIME seconds), and binding behind it would leave this run
    without one of its own the moment that one expires.
    """
    deadline = time.time() + seconds
    while True:
        server = socket.socket()
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            server.bind(("127.0.0.1", port))
        except OSError:
            server.close()
            if time.time() >= deadline:
                return None
            time.sleep(0.1)
            continue
        server.listen(16)
        return server


def serve(port, cert, key, pid_file):
    # Written before the bind, so the play's kill task also reaches a server
    # still waiting for a port another run's server holds.
    if pid_file:
        try:
            with open(pid_file, "w") as handle:
                handle.write(str(os.getpid()))
        except OSError:
            pass

    server = bind_within(port, LIFETIME)
    if server is None:
        return

    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    deadline = time.time() + LIFETIME
    handled = 0
    server.settimeout(1)
    while time.time() < deadline and handled < CONNECTIONS:
        try:
            conn, _ = server.accept()
        except OSError:
            continue
        try:
            with context.wrap_socket(conn, server_side=True) as tls:
                tls.settimeout(2)
                try:
                    tls.recv(1024)
                    tls.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
                except OSError:
                    pass
        except (OSError, ssl.SSLError):
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass
        handled += 1
    server.close()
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
serve(int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else None)
