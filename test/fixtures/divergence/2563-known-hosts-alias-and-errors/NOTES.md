# #2563 - known_hosts alias and failure shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2563
- Class: `kpg:known_hosts` coverage audit (kpg-playbook stats, 4.3% divergent share)
- Parity target: ansible-core 2.21.6

**What diverged.**

- Supplying both `name:` and its alias `host:` must emit
  `[WARNING]: Both option name and its alias host are set.` and use the ALIAS
  value (`module_utils` `_handle_aliases`). The plugin used `name` and never
  warned; the engine's controller-side argument validation also dropped the
  warning for a module-level spec rejection (`state: bogus`).
- A host without `ssh-keygen` on PATH must fail EVERY task, even a
  `state: absent` no-op: `enforce_state` calls `get_bin_path(required=True)`
  before its own "No key specified" check. The plugin only failed when it
  happened to run ssh-keygen, and with a made-up message
  (`Host parameter does not match ...`).
- `path:` pointing at a directory: real's text-mode `open()` raises, chained
  under `Failed to read '<path>'.`; the plugin crashed with a Crystal
  backtrace (`Plugin execution failed: read (...)`).
- A whitespace-only `key:` is truthy to Python: real runs sanity_check (which
  fails with ssh-keygen's rc) and, with `hash_host: true`, crashes in
  `hash_host_key` with `list index out of range`. The plugin treated it as no
  key.
- Whole-host `-R` failure is `run_command(check_rc=True)`'s fail_json
  (`cmd`/`rc`/`stdout`/`stderr` plus msg=stderr.rstrip()); the plugin invented
  `failed to remove <host>: ...` and dropped the run's output.

**Fix.** `plugins/known_hosts.cr` (alias resolution + warning, get_bin_path
probe, read/write/rename crash chains, Python truthiness, `-R` failure shape)
and `src/krikri/argspec_validator.cr` +
`src/krikri/task_executor/executor_task_exec.cr` (the `_handle_aliases`
warning rides a module-level spec rejection's result).

**Case layout.** One playbook; failure tasks are `ignore_errors: true` and
followed by a `to_json` debug so the registered shape is pinned. The last
tasks make `rmfail/` read-only and remove a whole host, pinning ssh-keygen's
own `mkstemp: Permission denied` failure. `khdir/.keep` exists only so the
directory ships in the repository.
