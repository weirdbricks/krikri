#!/usr/bin/env python3
# Fake DNS responder for issue #3391's TTL case. It models the one server
# behaviour the case needs: the RRSET-exists and "RRSET exists with this
# rdata" probes answer NOERROR, the TTL query returns host.example.com A with
# TTL 3000000000, and an update's added RR must carry one of the case's two
# uint32 TTLs (3000000000 for the no-op probe path, 4294967295 for the
# modify) - anything else (a clamped Int32 TTL) answers REFUSED, so the
# transcript pins the wire TTL as well as the result dict.
#
# The port is ephemeral and written to the path given as argv[1] (the
# playbook learns it from there), so parallel corpus shards cannot collide.
import os
import socket
import struct
import sys

TTL_QUERY = 3000000000
TTL_MAX = 4294967295
ALLOWED_ADD_TTLS = {TTL_QUERY, TTL_MAX}


def decode_name(message, pos):
    labels = []
    jumped = False
    next_pos = pos
    seen = 0
    while True:
        seen += 1
        if seen > 255 or pos >= len(message):
            raise ValueError("bad name")
        length = message[pos]
        if length == 0:
            if not jumped:
                next_pos = pos + 1
            break
        if (length & 0xC0) == 0xC0:
            if pos + 1 >= len(message):
                raise ValueError("bad pointer")
            pointer = ((length & 0x3F) << 8) | message[pos + 1]
            if not jumped:
                next_pos = pos + 2
            jumped = True
            pos = pointer
        elif (length & 0xC0) != 0:
            raise ValueError("bad label")
        else:
            if pos + 1 + length > len(message):
                raise ValueError("truncated label")
            labels.append(message[pos + 1:pos + 1 + length])
            pos += 1 + length
    return b".".join(labels) + b".", next_pos


def skip_rr(message, pos):
    _, pos = decode_name(message, pos)
    if pos + 10 > len(message):
        raise ValueError("truncated rr")
    class_code = struct.unpack("!H", message[pos + 2:pos + 4])[0]
    ttl = struct.unpack("!I", message[pos + 4:pos + 8])[0]
    rdlength = struct.unpack("!H", message[pos + 8:pos + 10])[0]
    start = pos + 10
    if start + rdlength > len(message):
        raise ValueError("truncated rdata")
    return start + rdlength, class_code, ttl, rdlength


def answer_update(message):
    flags = struct.unpack("!H", message[2:4])[0]
    qdcount, ancount, nscount, arcount = struct.unpack("!HHHH", message[4:12])
    pos = 12
    rcode = 0
    try:
        for _ in range(qdcount):  # zone section: ZNAME ZTYPE ZCLASS
            _, pos = skip_rr_zone(message, pos)
        prcount = ancount
        for _ in range(prcount):
            pos, _, _, _ = skip_rr(message, pos)
        for _ in range(nscount):  # RFC2136 UPDATE update RRs
            pos, class_code, ttl, rdlength = skip_rr(message, pos)
            if class_code == 1 and rdlength > 0 and ttl not in ALLOWED_ADD_TTLS:
                rcode = 5  # REFUSED: a clamped TTL is not what real sends
    except ValueError:
        rcode = 1
    header = message[0:2] + struct.pack("!H", (flags & 0x7800) | 0x8000 | rcode) + b"\x00" * 8
    return header


def skip_rr_zone(message, pos):
    name, pos = decode_name(message, pos)
    if pos + 4 > len(message):
        raise ValueError("truncated zone")
    if name.lower() != b"example.com.":
        raise ValueError("wrong zone")
    ztype, zclass = struct.unpack("!HH", message[pos:pos + 4])
    if ztype != 6 or zclass != 1:
        raise ValueError("bad zone section")
    return name, pos + 4


def answer_query(message):
    flags = struct.unpack("!H", message[2:4])[0]
    qname, pos = decode_name(message, 12)
    if pos + 4 > len(message):
        raise ValueError("truncated question")
    qtype, qclass = struct.unpack("!HH", message[pos:pos + 4])
    question = message[12:pos + 4]
    matches = qname.lower() == b"host.example.com." and qtype == 1 and qclass == 1
    header = message[0:2] + struct.pack("!H", (flags & 0x7800) | 0x8400 | (0 if matches else 3))
    header += struct.pack("!HHHH", 1, 1 if matches else 0, 0, 0)
    body = question
    if matches:
        body += b"\xc0\x0c" + struct.pack("!HH", 1, 1)
        body += struct.pack("!I", TTL_QUERY) + struct.pack("!H", 4) + bytes([10, 0, 0, 1])
    return header + body


def serve(conn):
    conn.settimeout(20)
    head = b""
    while len(head) < 2:
        chunk = conn.recv(2 - len(head))
        if not chunk:
            return
        head += chunk
    length = struct.unpack("!H", head)[0]
    message = b""
    while len(message) < length:
        chunk = conn.recv(length - len(message))
        if not chunk:
            return
        message += chunk
    opcode = (struct.unpack("!H", message[2:4])[0] >> 11) & 0xF
    response = answer_update(message) if opcode == 5 else answer_query(message)
    conn.sendall(struct.pack("!H", len(response)) + response)


info_path = sys.argv[1]
# The corpus harness spawns this helper from a process that holds the host
# compile lock, and it outlives that process by design; an inherited lock
# descriptor would keep the lock held for as long as the listener lives.
os.closerange(3, 256)
server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
server.bind(("127.0.0.1", 0))
server.listen(8)
server.settimeout(30)
with open(info_path, "w") as handle:
    handle.write(str(server.getsockname()[1]))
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
        os.unlink(info_path)
    except OSError:
        pass
