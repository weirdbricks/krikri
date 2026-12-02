#!/usr/bin/env python3
"""A Docker-API stub that reports one crash-looping container.

Docker keeps a container's State.Running true while its restart policy
waits out the backoff before retrying it, and lists that container with
State "restarting". That is opnfv/xtesting-jenkins:lts-slim on any host:
its CasC config ships without the matrix-auth plugin, so Jenkins exits on
every start and Docker restarts it forever. This stub answers the
endpoints docker_container reads for `state: started` with exactly that
pair of fields, so the check-mode verdict can be replayed without a
Docker daemon (podman has no restarting state: it reports such a
container stopped/exited, and both engines then agree on "changed").

Usage: fake-docker-api.py <port> <seconds to live>
"""
import json
import os
import re
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler

PORT = int(sys.argv[1])
TTL = float(sys.argv[2]) if len(sys.argv) > 2 else 15.0

CID = "a" * 64
IID = "sha256:" + "b" * 64
NAME = "jenkins"
IMAGE = "opnfv/xtesting-jenkins:lts-slim"

CONFIG = {
    "Hostname": NAME,
    "Domainname": "",
    "User": "",
    "AttachStdin": False,
    "AttachStdout": False,
    "AttachStderr": False,
    "Tty": False,
    "OpenStdin": False,
    "StdinOnce": False,
    "Env": [
        "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "JENKINS_OPTS=--prefix=/",
    ],
    "Cmd": None,
    "Image": IMAGE,
    "Volumes": None,
    "WorkingDir": "",
    "Entrypoint": None,
    "Labels": {},
    "ExposedPorts": None,
}

HOST_CONFIG = {
    "NetworkMode": "bridge",
    "RestartPolicy": {"Name": "always", "MaximumRetryCount": 0},
}

STATE = {
    "Status": "restarting",
    "Running": True,
    "Paused": False,
    "Restarting": True,
    "OOMKilled": False,
    "Dead": False,
    "Pid": 0,
    "ExitCode": 1,
    "Error": "",
    "StartedAt": "2026-01-12T10:00:00.000000000Z",
    "FinishedAt": "2026-01-12T10:00:01.000000000Z",
}

INSPECT = {
    "Id": CID,
    "Created": "2026-01-12T09:59:59.000000000Z",
    "Path": "jenkins.sh",
    "Args": [],
    "State": STATE,
    "Image": IID,
    "Name": "/" + NAME,
    "RestartCount": 12,
    "Driver": "overlay2",
    "Platform": "linux",
    "Mounts": [],
    "HostConfig": HOST_CONFIG,
    "Config": CONFIG,
    "NetworkSettings": {
        "Bridge": "docker0",
        "SandboxID": "",
        "HairpinMode": False,
        "Gateway": "172.17.0.1",
        "IPAddress": "172.17.0.2",
        "IPPrefixLen": 16,
        "MacAddress": "02:42:ac:11:00:02",
        "Ports": {},
        "Networks": {
            "bridge": {
                "IPAMConfig": None,
                "Links": None,
                "Aliases": None,
                "NetworkID": "c" * 64,
                "EndpointID": "",
                "Gateway": "172.17.0.1",
                "IPAddress": "172.17.0.2",
                "IPPrefixLen": 16,
                "IPv6Gateway": "",
                "GlobalIPv6Address": "",
                "GlobalIPv6PrefixLen": 0,
                "MacAddress": "02:42:ac:11:00:02",
                "DriverOpts": None,
            }
        },
    },
}

LIST_ENTRY = {
    "Id": CID,
    "Names": ["/" + NAME],
    "Image": IMAGE,
    "ImageID": IID,
    "Command": "jenkins.sh",
    "Created": 1768211999,
    "Ports": [],
    "Labels": {},
    "State": "restarting",
    "Status": "Restarting (1) 5 seconds ago",
    "HostConfig": {"NetworkMode": "bridge"},
    "NetworkSettings": {"Networks": {"bridge": {}}},
    "Mounts": [],
}

IMAGE_INSPECT = {
    "Id": IID,
    "RepoTags": [IMAGE],
    "RepoDigests": [],
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Architecture": "amd64",
    "Os": "linux",
    "Size": 712000000,
    "Config": CONFIG,
    "ContainerConfig": CONFIG,
    "RootFS": {"Type": "layers", "Layers": []},
}

BRIDGE_NETWORK = {
    "Name": "bridge",
    "Id": "c" * 64,
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Scope": "local",
    "Driver": "bridge",
    "EnableIPv6": False,
    "IPAM": {"Driver": "default", "Options": None, "Config": []},
    "Internal": False,
    "Attachable": False,
    "Ingress": False,
    "Containers": {},
    "Options": {},
    "Labels": {},
}


def route(method, path):
    """The (status, headers, body) for one request."""
    p = re.sub(r"^/v[0-9.]+", "", path.split("?")[0])
    if p.endswith("/_ping"):
        return 200, {"API-Version": "1.41", "Content-Type": "text/plain"}, b"OK"
    if p == "/version":
        return 200, {}, json.dumps({
            "Platform": {"Name": "stub"},
            "Version": "24.0.9",
            "ApiVersion": "1.41",
            "MinAPIVersion": "1.12",
            "Os": "linux",
            "Arch": "amd64",
            "KernelVersion": "stub",
            "BuildTime": "2026-01-01T00:00:00.000000000+00:00",
        }).encode()
    if p == "/info":
        return 200, {}, json.dumps({
            "ID": "stub",
            "Containers": 1,
            "Images": 1,
            "Driver": "overlay2",
            "DockerRootDir": "/var/lib/docker",
            "ServerVersion": "24.0.9",
            "Name": "stub",
            "OperatingSystem": "stub",
            "OSType": "linux",
            "Architecture": "x86_64",
            "NCPU": 2,
            "MemTotal": 2147483648,
            "KernelVersion": "stub",
        }).encode()
    if p == "/containers/json":
        return 200, {}, json.dumps([LIST_ENTRY]).encode()
    if method == "GET" and re.match(r"^/containers/[^/]+/json$", p):
        return 200, {}, json.dumps(INSPECT).encode()
    if method == "POST" and re.match(r"^/containers/[^/]+/start$", p):
        # A restarting container is already started: Docker's own 304.
        return 304, {}, b""
    if method == "GET" and re.match(r"^/images/.+/json$", p):
        return 200, {}, json.dumps(IMAGE_INSPECT).encode()
    if method == "GET" and p == "/images/json":
        return 200, {}, json.dumps([{
            "Id": IID,
            "RepoTags": [IMAGE],
            "RepoDigests": [],
            "Created": 1767225600,
            "Size": 712000000,
            "Labels": {},
        }]).encode()
    if method == "GET" and p == "/networks":
        return 200, {}, json.dumps([BRIDGE_NETWORK]).encode()
    if method == "GET" and re.match(r"^/networks/[^/]+$", p):
        return 200, {}, json.dumps(BRIDGE_NETWORK).encode()
    return 404, {}, json.dumps(
        {"message": "stub: no route for %s %s" % (method, path)}).encode()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _handle(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        status, headers, payload = route(self.command, self.path)
        self.send_response(status)
        for key, value in headers.items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = _handle
    do_POST = _handle
    do_PUT = _handle
    do_DELETE = _handle
    do_HEAD = _handle


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


# Exit on its own: the playbook backgrounds this and must not leak a daemon.
threading.Timer(TTL, lambda: os._exit(0)).start()
Server(("127.0.0.1", PORT), Handler).serve_forever()
