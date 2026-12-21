# #3154 - full byte-to-byte community.general.sudoers audit

- Issue: https://github.com/weirdbricks/krikri/issues/3154
- Class: compatibility audit (community.general 12.5.0, ansible-core 2.21.6)

## What diverged

- Successful writes/removals carried krikri-only `msg` fields; real's module
  wire is only `{changed}`.
- `commands` list handling: the parser comma-joined list members, splitting
  commands that themselves contain a comma, and a scalar string that looked
  like JSON was JSON-parsed instead of comma-split. Null `commands` now
  reproduces real's `can only join an iterable`, and scalar/list member type
  coercions match check_type_str.
- `defaults` is a 13.1.0 parameter; 12.5.0 rejects it as unsupported.
- Python truthiness/null shapes: an empty or null user/group now raises the
  unbound-owner crash, null `runas` omits `( )` while the empty string keeps
  it, and `host: null` renders the empty host.
- Check mode on a missing destination with `validation: absent` no longer
  builds content (real's write() returns first), so a missing owner succeeds.
- File paths follow `os.path.join` (an absolute `name` discards
  `sudoers_path`), OSErrors are rendered as Python's `[Errno N] ...: '<path>'`,
  and undecodable existing files produce Python's codec message.
- `visudo` is resolved through PATH + the appended sbin dirs like
  `get_bin_path` (a task-level fake `visudo` earlier in PATH now wins), and
  run_command's newline appended to `data` is sent on stdin.
- Validation failure keeps stdout/stderr and their `*_lines` pairs.

## Fixture

The scratch-only matrix above, using `fakebin/visudo` plus the host visudo,
scratch sudoers paths, and a binary invalid-UTF-8 fixture. `env.txt` pins
community.general 12.5.0; `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
