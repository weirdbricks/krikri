# 3123 - get_url plugin log/output on stdout corrupts module wire stream

- Issue: https://github.com/weirdbricks/krikri/issues/3123
- Class: tier-1 behaviour (task failure / exit code) with tier-2 structured
  output break (module stdout carried a log line ahead of the result JSON;
  daemon response framing desynchronized)

## What diverged

Real ansible-core 2.21.6 downloads `https://github.com/robots.txt` with
`get_url` and reports the task `changed`; krikri failed the task with
`Failed to parse plugin output` (`unexpected token '-12' at line 1, column 5`)
on the one-shot local path, and with `daemon frame too large (842019382 bytes)`
on the persistent-daemon path. Observed plugin stdout:

```
2026-12-20T20:23:50.392865Z   WARN - crystal.beryl.tls: TLS client connection to github.com negotiated X25519, not the hybrid post-quantum key exchange X25519MLKEM768: traffic recorded now is open to a future quantum computer
{"msg":"OK (30190 bytes)","status_code":200, ...}
```

## Why

Beryl's TLS handshake calls `Log.warn` when the negotiated key exchange is not
post-quantum, and Crystal's default `Log::IOBackend` writes to STDOUT.
krikri never configured `Log` and uses the plugin process's STDOUT as a strict
wire stream (result JSON for one-shot runs, length-prefixed daemon frames in
`--daemon` mode). Ansible's module protocol reserves module stdout for the
result JSON and sends diagnostics to stderr, so krikri now routes Crystal logs
to STDERR and redirects plugin STDOUT to STDERR around module dispatch /
`run_and_capture`.

## Fixture

`playbook.yml` is the issue's failing `get_url` task verbatim except `dest`
points into the case's scratch directory. `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`; like the other
internet-fetching corpus cases (2444, 3104) it needs network access.
