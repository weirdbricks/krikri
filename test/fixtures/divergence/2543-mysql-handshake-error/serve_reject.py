# Sessions that refuse every login (issue #2543's mysql_* cluster): the
# corpus has no MySQL server, and a fixed TCP port would collide across
# parallel shards. Like serve_once.py (1863) and serve_maria.py (2076) the
# socket lives at a short /tmp path because AF_UNIX caps the whole path at
# 108 bytes while the replay's scratch directory is longer; the playbook
# learns the path from the file this helper writes, which keeps it out of
# the transcript.
#
# Answers exactly one thing: the handshake response is met with an ERR
# packet (1045, "Access denied ..."), what a real server sends when the
# account's credentials are wrong. Both engines dial it - real ansible
# through PyMySQL's text protocol, krikri through its own client - and both
# must word the refusal through the module's mysql_connect wrapper.
#
# The listening socket outlives each session: the playbook runs four mysql
# tasks against it, one connection each.
import os
import socket
import struct
import sys

SERVER_VERSION = b"8.0.0"
NONCE = b"12345678abcdefghijkl"
ERRNO = 1045
MESSAGE = b"Access denied for user 'kpguser'@'localhost' (using password: YES)"

CAP_LONG_PASSWORD = 0x00000001
CAP_LONG_FLAG = 0x00000004
CAP_CONNECT_WITH_DB = 0x00000008
CAP_PROTOCOL_41 = 0x00000200
CAP_TRANSACTIONS = 0x00002000
CAP_SECURE_CONNECTION = 0x00008000
CAP_PLUGIN_AUTH = 0x00080000
CAPS = (CAP_LONG_PASSWORD | CAP_LONG_FLAG | CAP_CONNECT_WITH_DB | CAP_PROTOCOL_41 |
        CAP_TRANSACTIONS | CAP_SECURE_CONNECTION | CAP_PLUGIN_AUTH)


def packet(payload, seq):
    size = len(payload)
    return bytes([size & 0xFF, (size >> 8) & 0xFF, (size >> 16) & 0xFF, seq & 0xFF]) + payload


def read_packet(conn):
    header = b""
    while len(header) < 4:
        chunk = conn.recv(4 - len(header))
        if not chunk:
            return None
        header += chunk
    size = header[0] | (header[1] << 8) | (header[2] << 16)
    payload = b""
    while len(payload) < size:
        chunk = conn.recv(size - len(payload))
        if not chunk:
            return None
        payload += chunk
    return payload


def handshake():
    return (b"\x0a" + SERVER_VERSION + b"\x00" + struct.pack("<I", 1) + NONCE[:8] + b"\x00" +
            struct.pack("<H", CAPS & 0xFFFF) + b"\x21" + struct.pack("<H", 2) +
            struct.pack("<H", CAPS >> 16) + bytes([21]) + bytes(10) + NONCE[8:20] + b"\x00" +
            b"mysql_native_password\x00")


def err(errno, message):
    return b"\xff" + struct.pack("<H", errno) + b"#28000" + message


def serve(conn):
    conn.settimeout(20)
    conn.sendall(packet(handshake(), 0))
    read_packet(conn)  # HandshakeResponse41: the credentials are never checked
    conn.sendall(packet(err(ERRNO, MESSAGE), 2))


info_path = sys.argv[1]
# The corpus harness spawns this helper from a process that holds the host
# compile lock, and it outlives that process by design; an inherited lock
# descriptor would keep the lock held for as long as the listener lives.
os.closerange(3, 256)
path = "/tmp/krikri-mysql-2543-%d.sock" % os.getpid()
try:
    os.unlink(path)
except OSError:
    pass
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(8)
# Each play task dials immediately; an accept that stays idle this long
# means the run is over, so the listener stops instead of lingering.
server.settimeout(60)
# The listener is up before the path file exists, so the playbook's wait cannot
# race the module's connect.
with open(info_path, "w") as handle:
    handle.write(path)
try:
    while True:
        try:
            connection, _ = server.accept()
        except socket.timeout:
            break
        try:
            serve(connection)
        except OSError:
            pass
        finally:
            connection.close()
except OSError:
    pass
finally:
    server.close()
    try:
        os.unlink(path)
    except OSError:
        pass
