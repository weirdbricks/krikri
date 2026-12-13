# One MariaDB-shaped session on a UNIX socket (issue #2076): the corpus has no
# MariaDB server, and a fixed TCP port would collide across parallel shards.
# Like serve_once.py (1863) the socket lives at a short /tmp path because
# AF_UNIX caps the whole path at 108 bytes while the replay's scratch
# directory is longer; the playbook learns the path from the file this helper
# writes, which keeps it out of the transcript.
#
# What it has to answer is only what one password-creating mysql_user run asks:
# SELECT VERSION() (the collection's MariaDB detection), the mysql.user
# existence probe (no rows, so the account is created), the
# mysql_native_password hash query, and the CREATE USER itself. Both engines
# dial it - real ansible through PyMySQL's text protocol, krikri through its
# own prepared-statement client - so the command loop speaks both.
import os
import socket
import struct
import sys

SERVER_VERSION = b"11.8.9-MariaDB-ubu2404"
NONCE = b"12345678abcdefghijkl"
# A MariaDB-shaped hash for the account's password; the value is never read
# back, it only has to be a string the client can bind into CREATE USER.
FAKE_HASH = b"*" + b"A" * 40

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


def lenenc(value):
    return bytes([len(value)]) + value


OK = b"\x00\x00\x00\x02\x00\x00\x00"
EOF = b"\xfe\x00\x00\x02\x00"


def handshake():
    return (b"\x0a" + SERVER_VERSION + b"\x00" + struct.pack("<I", 1) + NONCE[:8] + b"\x00" +
            struct.pack("<H", CAPS & 0xFFFF) + b"\x21" + struct.pack("<H", 2) +
            struct.pack("<H", CAPS >> 16) + bytes([21]) + bytes(10) + NONCE[8:20] + b"\x00" +
            b"mysql_native_password\x00")


LONGLONG = 0x08
VAR_STRING = 0xFD


def column_definition(name, kind=VAR_STRING):
    return (lenenc(b"def") + lenenc(b"") + lenenc(b"") + lenenc(b"") + lenenc(name) +
            lenenc(name) + b"\x0c" + b"\x21\x00" + bytes(4) + bytes([kind]) + bytes(2) + b"\x00" + bytes(2))


def classify(statement):
    """(column type, rows) for one statement; a type of 0 is an OK, no result set."""
    text = statement.decode("utf-8", "replace").upper()
    if "VERSION(" in text:
        return VAR_STRING, [[SERVER_VERSION]]
    # module_utils/user.py's existence probe counts the account's rows and
    # compares the count with 0, so the column has to be an integer one.
    if "COUNT(" in text:
        return LONGLONG, [[b"0"]]
    if "SHA1(" in text or "CONCAT(" in text:
        return VAR_STRING, [[FAKE_HASH]]
    if text.strip().startswith("SELECT"):
        return VAR_STRING, []
    return 0, []


def write_text_result(conn, kind, rows):
    conn.sendall(packet(b"\x01", 1))
    conn.sendall(packet(column_definition(b"value", kind), 2))
    conn.sendall(packet(EOF, 3))
    seq = 4
    for row in rows:
        conn.sendall(packet(b"".join(lenenc(value) for value in row), seq))
        seq += 1
    conn.sendall(packet(EOF, seq))


def write_binary_result(conn, kind, rows):
    conn.sendall(packet(b"\x01", 1))
    conn.sendall(packet(column_definition(b"value", kind), 2))
    conn.sendall(packet(EOF, 3))
    seq = 4
    for row in rows:
        conn.sendall(packet(b"\x00\x00" + b"".join(lenenc(value) for value in row), seq))
        seq += 1
    conn.sendall(packet(EOF, seq))


def serve(conn):
    conn.settimeout(20)
    conn.sendall(packet(handshake(), 0))
    if read_packet(conn) is None:
        return
    conn.sendall(packet(OK, 2))
    prepared = b""
    while True:
        command = read_packet(conn)
        if not command:
            return
        kind = command[0]
        if kind == 0x01:  # COM_QUIT
            return
        if kind == 0x16:  # COM_STMT_PREPARE
            prepared = command[1:]
            column_kind, _ = classify(prepared)
            columns = 0 if column_kind == 0 else 1
            params = prepared.count(b"?")
            conn.sendall(packet(b"\x00" + struct.pack("<I", 1) + struct.pack("<H", columns) +
                                struct.pack("<H", params) + b"\x00" + bytes(2), 1))
            for _ in range(params):
                conn.sendall(packet(column_definition(b"param"), 2))
            if params > 0:
                conn.sendall(packet(EOF, 3))
            for _ in range(columns):
                conn.sendall(packet(column_definition(b"value", column_kind), 2))
            if columns > 0:
                conn.sendall(packet(EOF, 3))
        elif kind == 0x17:  # COM_STMT_EXECUTE
            column_kind, rows = classify(prepared)
            if column_kind == 0:
                conn.sendall(packet(OK, 1))
            else:
                write_binary_result(conn, column_kind, rows)
        elif kind == 0x19:  # COM_STMT_CLOSE: no response
            continue
        elif kind == 0x03:  # COM_QUERY
            column_kind, rows = classify(command[1:])
            if column_kind == 0:
                conn.sendall(packet(OK, 1))
            else:
                write_text_result(conn, column_kind, rows)
        else:  # COM_PING, COM_INIT_DB, COM_STMT_RESET, ...
            conn.sendall(packet(OK, 1))


info_path = sys.argv[1]
path = "/tmp/krikri-mysql-2076-%d.sock" % os.getpid()
try:
    os.unlink(path)
except OSError:
    pass
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
# The listener is up before the path file exists, so the playbook's wait cannot
# race the module's connect.
with open(info_path, "w") as handle:
    handle.write(path)
connection, _ = server.accept()
try:
    serve(connection)
except OSError:
    pass
finally:
    connection.close()
    server.close()
    os.unlink(path)
