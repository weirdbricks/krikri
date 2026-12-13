"""A minimal stand-in for redis-py, the library community.general.redis
imports (issue #2229).

The case replays on a machine with no redis-py installed - and none is
needed: this module offers the few names the module touches
(`Redis`/`StrictRedis`, `__version__`) and speaks the same RESP commands
to test/fixtures/divergence/2229-claranet-redis-config-check-mode's
fake_redis.py that the real library would send to a real server.
`ConnectionError`'s text is redis-py's own, so a refused connect reads
the same on both sides.
"""

import socket

__version__ = "5.0.0"


class RedisError(Exception):
    pass


class ConnectionError(RedisError):
    pass


class StrictRedis:
    def __init__(self, host="localhost", port=6379, password=None, db=None, **_kwargs):
        self.host = host
        self.port = port
        self.password = password
        self.db = db
        self._sock = None

    def connect(self):
        try:
            self._sock = socket.create_connection((self.host, self.port), timeout=10)
        except OSError as error:
            raise ConnectionError(
                "Error %s connecting to %s:%s. %s."
                % (error.args[0], self.host, self.port, error.strerror)
            )
        if self.password:
            self.execute_command("AUTH", self.password)
        if self.db:
            self.execute_command("SELECT", self.db)

    def execute_command(self, *args):
        if self._sock is None:
            self.connect()
        payload = ("*%d\r\n" % len(args)).encode()
        for arg in args:
            data = str(arg).encode()
            payload += b"$%d\r\n%s\r\n" % (len(data), data)
        self._sock.sendall(payload)
        return self.read_reply()

    def read_reply(self):
        line = self.read_line()
        kind, rest = line[:1], line[1:]
        if kind == b"+":
            return rest.decode()
        if kind == b"-":
            raise RedisError(rest.decode())
        if kind == b":":
            return int(rest)
        if kind == b"$":
            length = int(rest)
            if length < 0:
                return None
            return self.read_exact(length + 2)[:-2].decode()
        if kind == b"*":
            count = int(rest)
            if count < 0:
                return None
            return [self.read_reply() for _ in range(count)]
        raise RedisError("Protocol error: %r" % line)

    def read_line(self):
        data = b""
        while not data.endswith(b"\r\n"):
            chunk = self._sock.recv(1)
            if not chunk:
                raise ConnectionError("Connection closed by server.")
            data += chunk
        return data[:-2]

    def read_exact(self, length):
        data = b""
        while len(data) < length:
            chunk = self._sock.recv(length - len(data))
            if not chunk:
                raise ConnectionError("Connection closed by server.")
            data += chunk
        return data

    def ping(self):
        return self.execute_command("PING") == "PONG"

    def config_get(self, name):
        response = self.execute_command("CONFIG", "GET", name) or []
        return dict(zip(response[::2], response[1::2]))

    def config_set(self, name, value):
        self.execute_command("CONFIG", "SET", name, value)

    def info(self):
        text = self.execute_command("INFO") or ""
        fields = {}
        for line in text.splitlines():
            if ":" in line:
                key, value = line.split(":", 1)
                fields[key] = int(value) if value.isdigit() else value
        return fields

    def slaveof(self, host=None, port=None):
        if host is None:
            self.execute_command("SLAVEOF", "NO", "ONE")
        else:
            self.execute_command("SLAVEOF", host, port)
        return True

    def flushall(self):
        self.execute_command("FLUSHALL")
        return True

    def flushdb(self):
        self.execute_command("FLUSHDB")
        return True


Redis = StrictRedis
