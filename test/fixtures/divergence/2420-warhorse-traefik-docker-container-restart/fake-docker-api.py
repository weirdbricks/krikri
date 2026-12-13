#!/usr/bin/env python3
"""A Docker-API stub that reports one running container.

warhorse.traefik_docker notifies a `restart traefik container` handler
(tasks/traefik.yml's `setup : create traefik configuration` copy) and the
handler is nothing but `community.docker.docker_container: name: traefik,
restart: true`. Real's docker_container reaches its restart branch for a
matching RUNNING container and reports changed (container_restart always
sets results["changed"] = True); this stub answers the endpoints that
decision reads, plus the restart itself, so the task's verdict can be
replayed without a Docker daemon - and without mutating the machine.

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

CID = "d" * 64
IID = "sha256:" + "e" * 64
NAME = "traefik"
IMAGE = "traefik:v3.2"

CONFIG = {
    "Hostname": CID[:12],
    "Domainname": "",
    "User": "",
    "AttachStdin": False,
    "AttachStdout": False,
    "AttachStderr": False,
    "Tty": False,
    "OpenStdin": False,
    "StdinOnce": False,
    "Env": ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"],
    "Cmd": ["--configFile=/etc/traefik/traefik.yml"],
    "Image": IMAGE,
    "Volumes": None,
    "WorkingDir": "",
    "Entrypoint": None,
    "Labels": {},
    "ExposedPorts": {"80/tcp": {}, "443/tcp": {}},
}

HOST_CONFIG = {
    "NetworkMode": "traefik",
    "RestartPolicy": {"Name": "unless-stopped", "MaximumRetryCount": 0},
}

STATE = {
    "Status": "running",
    "Running": True,
    "Paused": False,
    "Restarting": False,
    "OOMKilled": False,
    "Dead": False,
    "Pid": 4242,
    "ExitCode": 0,
    "Error": "",
    "StartedAt": "2026-01-12T10:00:00.000000000Z",
    "FinishedAt": "2026-01-12T09:59:59.000000000Z",
}

INSPECT = {
    "Id": CID,
    "Created": "2026-01-12T09:59:58.000000000Z",
    "Path": "/entrypoint.sh",
    "Args": ["--configFile=/etc/traefik/traefik.yml"],
    "State": STATE,
    "Image": IID,
    "Name": "/" + NAME,
    "RestartCount": 0,
    "Driver": "overlay2",
    "Platform": "linux",
    "Mounts": [],
    "HostConfig": HOST_CONFIG,
    "Config": CONFIG,
    "NetworkSettings": {
        "Bridge": "",
        "SandboxID": "",
        "HairpinMode": False,
        "Gateway": "172.20.0.1",
        "IPAddress": "172.20.0.2",
        "IPPrefixLen": 16,
        "MacAddress": "02:42:ac:14:00:02",
        "Ports": {},
        "Networks": {
            "traefik": {
                "IPAMConfig": None,
                "Links": None,
                "Aliases": [CID[:12]],
                "NetworkID": "f" * 64,
                "EndpointID": "",
                "Gateway": "172.20.0.1",
                "IPAddress": "172.20.0.2",
                "IPPrefixLen": 16,
                "IPv6Gateway": "",
                "GlobalIPv6Address": "",
                "GlobalIPv6PrefixLen": 0,
                "MacAddress": "02:42:ac:14:00:02",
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
    "Command": "--configFile=/etc/traefik/traefik.yml",
    "Created": 1768211998,
    "Ports": [],
    "Labels": {},
    "State": "running",
    "Status": "Up 3 minutes",
    "HostConfig": {"NetworkMode": "traefik"},
    "NetworkSettings": {"Networks": {"traefik": {}}},
    "Mounts": [],
}

IMAGE_INSPECT = {
    "Id": IID,
    "RepoTags": [IMAGE],
    "RepoDigests": [],
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Architecture": "amd64",
    "Os": "linux",
    "Size": 180000000,
    "Config": CONFIG,
    "ContainerConfig": CONFIG,
    "RootFS": {"Type": "layers", "Layers": []},
}

TRAEFIK_NETWORK = {
    "Name": "traefik",
    "Id": "f" * 64,
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Scope": "local",
    "Driver": "bridge",
    "EnableIPv6": False,
    "IPAM": {
        "Driver": "default",
        "Options": None,
        "Config": [{"Subnet": "172.20.0.0/16", "Gateway": "172.20.0.1"}],
    },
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
    # Real's container_restart posts to /containers/<id>/restart; krikri
    # reaches the same end state through the stop+start endpoints. All
    # three are accepted so either engine's call is a plain success.
    if method == "POST" and re.match(r"^/containers/[^/]+/(restart|stop|start)$", p):
        return 204, {}, b""
    if method == "GET" and re.match(r"^/images/.+/json$", p):
        return 200, {}, json.dumps(IMAGE_INSPECT).encode()
    if method == "GET" and p == "/images/json":
        return 200, {}, json.dumps([{
            "Id": IID,
            "RepoTags": [IMAGE],
            "RepoDigests": [],
            "Created": 1767225600,
            "Size": 180000000,
            "Labels": {},
        }]).encode()
    if method == "GET" and p == "/networks":
        return 200, {}, json.dumps([TRAEFIK_NETWORK]).encode()
    if method == "GET" and re.match(r"^/networks/[^/]+$", p):
        return 200, {}, json.dumps(TRAEFIK_NETWORK).encode()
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
