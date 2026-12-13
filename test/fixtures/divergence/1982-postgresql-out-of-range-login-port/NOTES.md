# 1982 - an out-of-range login_port was worded as a host-name failure

- Issue: https://github.com/weirdbricks/krikri/issues/1982
- Found while fixing #1980; distinct from #1981 (a value too wide for
  Int32 fails libpq's option parse instead).

## What diverged

`community.postgresql.*`'s `login_port` in Int32's range but outside
1..65535 passes libpq's option parse; PQconnectPoll's own range check
(`thisport < 1 || thisport > 65535`, fe-connect.c, run for every host
type before the TCP/socket switch) refuses it with

```
invalid port number: "<port>"
```

- no `connection to server at ...` prefix (emitHostIdentityInfo never
  ran), and the same wording on the Unix-socket path, where krikri used
  to build `.s.PGSQL.65536` and word a socket-path miss.

krikri instead dialed port 0's residue ("Connection refused"), crashed on
a negative port's URI ("Invalid URI: bad port"), or reported the
unresolvable-host wording (the original report, for 70000 on TCP).

## What this case pins

All three host-independent shapes: port 0 and -1 on TCP, 65536 on an
explicit (missing) Unix socket. No server is needed - nothing is ever
dialed. The TCP out-of-16-bit case (70000, the report's original) is the
same wording, pinned in `test/unit/postgresql_connection_test.cr` and
`test/integration/postgresql_connection_messages_test.cr`. Related:
#1981 (the option-parse wording its Int32 refusal shares the funnel
with).
