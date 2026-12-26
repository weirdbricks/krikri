# #3563 - lookup load failure outside task arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3563
- Task: `when: lookup('hashi_vault', ...)` and a `template:` source calling it,
  on a controller with community.hashi_vault but no `hvac`
- Class: tier 1 output (error chain)

**What diverged.** Real ansible prints "... failed to load." and the plugin's
reason as a separate `<<< caused by >>>` record. krikri did that only for task
arguments and kept "failed to load: <reason>" on one line in conditions,
`debug var:`, template files and loop sources.

**Fixture.** `lookup_plugins/wrapped_import.py` fails to load the way
hashi_vault's wrapped `hvac` import does, without depending on the collection,
the library or the host name its message carries. `bare_import.py` pins the
other side: a bare ImportError stays on one line. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.

`assert:`, `failed_when:`, `changed_when:` and `until:` are left out: a failing
lookup in those crashes krikri before any chain is printed, a separate defect.
