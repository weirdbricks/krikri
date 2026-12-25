# 3517 - url lookup answered "undefined" on a refused connection

- Issue: https://github.com/weirdbricks/krikri/issues/3517

## What diverged

The hand-rolled evaluator's copy of the `url` lookup (lookup_scalar.cr)
rescued every socket error and answered "undefined", so a task that
used `lookup('url', ...)` carried on with the string. Real ansible-core
2.21.6 fails the task with `Failed lookup url for <url>: <urlopen error
[Errno 111] Connection refused>`. The two copies of the fetch are now
one implementation (LookupPlugins.fetch_url_lines).

## What this case pins

A task argument that calls the url lookup against 127.0.0.1:1, where
nothing listens. The transcript is the task failure only, so it does not
depend on the host beyond the port being closed.
