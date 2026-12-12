# 2577 - firewalld: the runtime shapes under --check

- Issue: https://github.com/weirdbricks/krikri/issues/2577
- Module: `ansible.posix.firewalld` (ansible.posix 2.1.0, ansible-core 2.21.6)
- Class: check mode on the non-permanent path

Same input as `2577-firewalld-runtime-shapes` (see its NOTES.md for the
stub/fake-daemon arrangement and the seven divergences fixed), replayed
with `--check`.

This pins the check-mode halves that differ from the real run: a transaction
that would change calls `exit_json(changed=True)` immediately - registered
as `{changed}` with no `msg` key and no mutation - while an already-converged
task reports the bare context msg. It also covers the guard and parsing
errors, which are raised exactly as in a real run (before any check-mode
branch), and the undefined-service case, where the list probe reads "not
enabled" and check mode exits changed *before* the add that would fail with
INVALID_SERVICE.

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6 + ansible.posix 2.1.0.
