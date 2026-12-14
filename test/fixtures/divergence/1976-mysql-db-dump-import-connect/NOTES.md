# 1976 - mysql_db dump/import never connected before shelling out

- Issue: https://github.com/weirdbricks/krikri/issues/1976
- Follow-up from #1961. Fixture made environment-independent by #2844.

## What diverged

Real `mysql_db.py` calls `mysql_connect(..., connect_timeout=connect_timeout)`
before any state branch, so `state: dump`, `state: import` and their
check-mode exits all fail at the connect, against any host that cannot be
reached:

```
unable to find <HOME>/.my.cnf. Exception message:
(2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection
refused)")
```

krikri's dump/import path went straight to `mysqldump`/`mysql` without a
plugin-side connection, so the task waited out the CLI's own OS-level
connect timeout instead (and check mode reported `changed` without ever
touching the server).

## What this case pins

All three tasks: dump, import and a check-mode dump. None can mutate
anything, because the connect - and its failure - happens before the CLI
runs. `ignore_errors` keeps every wrapper in one transcript.

The target is `127.0.0.1:33399` (a closed local port, the same convention as
1962), not a blackholed TEST-NET-1 address. A blackholed connect alternates
between `(timed out)` and an ICMP unreachable's errno between two runs of the
SAME engine on the same host (issue #2844), so the recording could only ever
pin whichever one its own capture saw. A refused port fails identically on
every run and still proves the connect happens before `mysqldump`/`mysql`:

```
unable to find <HOME>/.my.cnf. Exception message:
(2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection
refused)")
```

## Known remaining differences (not this issue)

- A reachable server still sees no dump/import existence handling: real
  fails a dump of a missing database ("Cannot dump database(s) ... - not
  found") and creates a missing database before an import, while krikri
  hands the name to the CLI. A live-server case for that needs its own issue.
- A reachable server's check-mode dump still exits krikri's way ("Would
  dump ...") instead of real's `changed`/`db`/`db_list` shape.
- An authentication failure (MySQL 1045) is wrapped by krikri's
  `query_failed` wording rather than real's unable-to-connect wrapper; that
  predates this case and also affects `state: present`/`absent`.
