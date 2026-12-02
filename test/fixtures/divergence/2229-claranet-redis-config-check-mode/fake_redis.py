#!/usr/bin/env python3
"""A tiny RESP server standing in for the redis instance claranet.redis
configures, so this case can replay in-process (issue #2229).

The values below are the role's own `_redis_conf_final` map, already
applied to the instance - which is why real Ansible answers `ok` for each
CONFIG GET under --check. `maxmemory` is deliberately left stale so the
loop also pins the changed/unchanged split and the check-mode no-write.
"""

import socketserver
import sys

CONFIG = {
    "appendfilename": "6379.aof",
    "bind": "0.0.0.0",
    "dbfilename": "6379.dbf",
    "dir": "/var/lib/redis",
    "logfile": "/var/log/redis/redis-server_6379.log",
    "maxmemory": "536870912",
    "maxmemory-policy": "allkeys-lru",
    "pidfile": "/var/run/redis/redis-server_6379.pid",
    "port": "6379",
    "protected-mode": "no",
    "replica-priority": "100",
    "save": "900 1 300 100 60 10000",
    "supervised": "systemd",
}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        while True:
            args = self.read_command()
            if args is None:
                return
            self.reply(args)

    def read_command(self):
        header = self.rfile.readline()
        if not header:
            return None
        line = header.rstrip(b"\r\n")
        if not line.startswith(b"*"):
            return [line.decode()]
        args = []
        for _ in range(int(line[1:])):
            length = int(self.rfile.readline().rstrip(b"\r\n")[1:])
            args.append(self.rfile.read(length).decode())
            self.rfile.read(2)
        return args

    def reply(self, args):
        command = args[0].upper()
        if command == "PING":
            self.send(b"+PONG\r\n")
        elif command == "CONFIG" and len(args) >= 3:
            self.config_reply(args)
        elif command == "INFO":
            body = "role:master\r\nmaster_host:127.0.0.1\r\nmaster_port:6379\r\n"
            self.send(("$%d\r\n%s\r\n" % (len(body), body)).encode())
        else:
            self.send(b"+OK\r\n")

    def config_reply(self, args):
        name = args[2]
        if args[1].upper() == "SET":
            CONFIG[name] = args[3]
            self.send(b"+OK\r\n")
            return
        value = CONFIG.get(name)
        if value is None:
            self.send(b"*0\r\n")
            return
        self.send(("*2\r\n$%d\r\n%s\r\n$%d\r\n%s\r\n" % (len(name), name, len(value), value)).encode())

    def send(self, data):
        self.wfile.write(data)
        self.wfile.flush()


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    with Server(("127.0.0.1", int(sys.argv[1])), Handler) as server:
        server.serve_forever()
