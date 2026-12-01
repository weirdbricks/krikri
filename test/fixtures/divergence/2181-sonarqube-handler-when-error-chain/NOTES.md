# Issue #2181

https://github.com/weirdbricks/krikri/issues/2181

Role: `lean_delivery.sonarqube` (rocky), round round29935995, `--check`.

## What diverged

A handler whose own `when:` raises printed only its `fatal:` line in krikri;
real prints the two-level `[ERROR]: Task failed:` chain (task Origin, then
`<<< caused by >>>` with the `when:` value's Origin) under the
`RUNNING HANDLER` banner, before the same fatal line.

In check mode the role's `Wait for Sonarqube` uri handler skips, so the
`uri_result` it registers is a result dict with no `content` key, and the
following `Show logs` handler's `when: "'UP' not in uri_result.content"`
raises on the attribute access. Both handlers are copied verbatim from the
role's `handlers/main.yml`; the play only notifies them in the role's own
restart order.

Task YAML from:
`roles/lean_delivery.sonarqube/handlers/main.yml` lines 52-67.
