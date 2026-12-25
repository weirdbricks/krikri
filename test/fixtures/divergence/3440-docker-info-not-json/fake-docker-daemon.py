#!/usr/bin/env python3
# A fake Docker daemon on a unix socket for one docker_container corpus case
# (issues #3440/#3441). Started by start-daemon (the first task of the case's
# playbook) under a profile name; the profile picks the route table. There is
# no real daemon behind it: the routes are the same shapes the unit tests'
# fake daemons serve (DCN_*/DDF_* fixtures), so a case pins the module's
# behaviour against the daemon answers, not against a live dockerd.
#
# The socket is <this dir>/d.sock. The daemon detaches (double fork), then
# exits after 30s without a connection, so a replay leaves nothing listening
# behind. The parent process (the start-daemon task) exits as soon as the
# socket exists.
import os, re, socket, sys, threading, time

PROFILE = sys.argv[1] if len(sys.argv) > 1 else "empty-list"
SOCK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "d.sock")
CID = "c0ffee00000000000000000000000000000000000000000000000000000000ee"
VERSION = '{"ApiVersion":"1.43","MinAPIVersion":"1.12","Version":"27.0.0","Os":"linux","Arch":"amd64"}'
INFO = '{"OSType":"linux","Architecture":"x86_64","ServerVersion":"27.0.0"}'
LIST = '[{"Id":"' + CID + '","Names":["/ddf-web"],"Image":"busybox","ImageID":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","Command":"sh","Created":1767225601,"Ports":[],"Labels":{},"State":"exited","Status":"Exited (0) 1 second ago","HostConfig":{"NetworkMode":"default"},"NetworkSettings":{"Networks":{}},"Mounts":[]}]'
CONTAINER = '{"Id":"' + CID + '","Created":"2026-01-01T00:00:01.000000000Z","Path":"sh","Args":[],"State":{"Status":"exited","Running":false,"Paused":false,"Restarting":false,"OOMKilled":false,"Dead":false,"Pid":0,"ExitCode":0,"Error":"","StartedAt":"2026-01-01T00:00:02.000000000Z","FinishedAt":"2026-01-01T00:00:03.000000000Z"},"Image":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","Name":"/ddf-web","RestartCount":0,"Driver":"overlay2","Mounts":[],"HostConfig":{"NetworkMode":"default","LogConfig":{"Type":"json-file","Config":{}},"RestartPolicy":{"Name":"no","MaximumRetryCount":0}},"Config":{"Hostname":"ddf-web","Env":[],"Cmd":["sh"],"Image":"busybox","Volumes":null,"WorkingDir":"","Entrypoint":null,"Labels":{},"ExposedPorts":null,"Tty":false},"NetworkSettings":{"Networks":{}}}'
IMAGE = '{"Id":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","RepoTags":["busybox:latest"],"RepoDigests":[],"Created":"2026-01-01T00:00:00.000000000Z","Architecture":"amd64","Os":"linux","Config":{"Env":["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"],"Cmd":["sh"],"Image":"busybox","WorkingDir":"","Entrypoint":null,"Labels":{},"ExposedPorts":null}}'
IMAGES = '[{"Id":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","ParentId":"","RepoTags":["busybox:latest"],"RepoDigests":[],"Created":1767225600,"Size":1,"SharedSize":-1,"Containers":-1,"Labels":{}}]'

EXISTING = [
  ("GET", r"^/version$", 200, VERSION),
  ("GET", r"^/containers/json$", 200, LIST),
  ("GET", r"^/containers/" + CID + r"/json$", 200, CONTAINER),
  ("GET", r"^/images/json$", 200, IMAGES),
  ("GET", r"^/images/[^/]+/json$", 200, IMAGE),
]

def routes():
    if PROFILE == "empty-list":
        return EXISTING[:1] + [("GET", r"^/info$", 200, INFO)] + EXISTING[1:]
    if PROFILE == "info-500":
        return EXISTING + [("GET", r"^/info$", 500, '{"message":"info broke"}')]
    if PROFILE == "info-notjson":
        return EXISTING + [("GET", r"^/info$", 200, "not json")]
    if PROFILE == "version-500":
        return [("GET", r"^/version$", 500, '{"message":"version broke"}')]
    if PROFILE == "logs-500":
        return EXISTING + [
          ("GET", r"^/info$", 200, INFO),
          ("POST", r"^/containers/(?!json)[^/]+(/start|/wait)$", 204, ""),
          ("POST", r"^/containers/create$", 201, '{"Id":"' + CID + '","Warnings":[]}'),
          ("GET", r"^/containers/" + CID + r"/logs$", 500, '{"message":"logs broke"}'),
        ]
    return EXISTING[:1]

def handle(conn, table):
    try:
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = conn.recv(65536)
            if not chunk:
                return
            data += chunk
        head, _, body = data.partition(b"\r\n\r\n")
        lines = head.decode("latin1").split("\r\n")
        parts = lines[0].split(" ")
        method, raw_path = parts[0], parts[1]
        m = re.search(r"(?i)content-length:\s*(\d+)", head.decode("latin1"))
        if m:
            need = int(m.group(1))
            while len(body) < need:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                body += chunk
        path = re.sub(r"^/v\d+(\.\d+)?", "", raw_path.split("?")[0])
        status, payload = 404, '{"message":"fake-docker-daemon: no route"}'
        for meth, pat, st, b in table:
            if meth == method and re.match(pat, path):
                status, payload = st, b
                break
        reason = {200: "OK", 201: "Created", 204: "No Content", 404: "Not Found", 500: "Internal Server Error"}.get(status, "OK")
        raw = payload.encode()
        conn.sendall(("HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n" % (status, reason, len(raw))).encode() + raw)
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass

def main():
    # Double-fork: the task's process exits at once; the daemon is reparented
    # to init and holds no pipe, file or tty the task waits on.
    if os.fork() > 0:
        os._exit(0)
    os.setsid()
    if os.fork() > 0:
        os._exit(0)
    devnull = os.open(os.devnull, os.O_RDWR)
    os.dup2(devnull, 0)
    os.dup2(devnull, 1)
    os.dup2(devnull, 2)
    if devnull > 2:
        os.close(devnull)
    try:
        os.unlink(SOCK)
    except FileNotFoundError:
        pass
    table = routes()
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(SOCK)
    srv.listen(50)
    srv.settimeout(1.0)
    last = time.time()
    while time.time() - last < 30:
        try:
            conn, _ = srv.accept()
        except socket.timeout:
            continue
        last = time.time()
        threading.Thread(target=handle, args=(conn, table), daemon=True).start()
    try:
        os.unlink(SOCK)
    except FileNotFoundError:
        pass

main()
