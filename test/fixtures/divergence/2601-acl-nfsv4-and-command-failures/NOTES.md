# #2601 - ansible.posix.acl binary lookup, command failures and crash paths

- Issue: https://github.com/weirdbricks/krikri/issues/2601
- Module: `ansible.posix.acl` (native plugin, `plugins/acl.cr`)

kpg's `multi-acl-happy` playbooks sample the argument spec randomly, so they
routinely hand acl `use_nfsv4_acls: true` (with `state: query`, `present` or
`absent`) and random `entity`/`permissions`/`entry` strings. The divergent
rows all traced to shapes the plugin got wrong:

1. **Binary lookup.** Real's `build_command` resolves every binary through
   `module.get_bin_path(..., required=True)` before spawning anything, so on
   a host without the NFSv4 tools (the `acl` package ships only
   `getfacl`/`setfacl`) `use_nfsv4_acls: true` fails with
   `Failed to find required executable "nfs4_getfacl" in paths: ...`.
   krikri ran the missing binary and reported its own
   `failed to execute: ...` text. The resolved absolute path also means a
   failing `setfacl` reports `/usr/bin/setfacl` as its `cmd`.
2. **run_command(check_rc=True) failure shape.** Real registers
   `{changed, failed, deprecations, exception, msg, rc, cmd, stdout, stderr,
   stdout_lines, stderr_lines}` with `msg` = the rstripped stderr; krikri
   registered a synthesised `failed to execute: <cmd>\n<stderr>` message and
   none of the other keys.
3. **Module crash paths.** `build_entry` concatenates the permissions with
   the NFSv4 `tcy` suffix, so an unset `permissions` with
   `use_nfsv4_acls: true` raises Python's TypeError, and `split_entry`'s
   `t, e, p = a` unpack raises when the section count is not three after the
   `d`/`default` shift (`user:nobody:rw:x` keeps four, `d:x` keeps one).
   Real reports those as module crashes ("Task failed: Module failed: ...")
   with no `deprecations` entry; krikri silently accepted them.
4. **Trailing empty section.** `entry: "user:nobody:"` unpacks to three
   sections (Python keeps trailing empties) and collapses to
   `-m user:nobody`, which setfacl rejects with `Option -m incomplete`;
   krikri dropped the empty section while splitting and set the ACL instead.

All acl tasks in this case fail before they would change an ACL, so the
transcript is the same on a filesystem without working POSIX ACL writes: the
suite's scratch tree lives under an ecryptfs home, where `setfacl -m` reports
success but changes nothing, so a state-changing task's `changed`/`acl` output
is not reproducible there. Happy-path parity (present/absent/query,
default and recursive entries, `recalculate_mask`, check mode) was verified
directly against real `ansible-playbook` 2.21.6 on a tmpfs path instead.

`env.txt` pins the same collection tree for the recording and the replay,
the way `2536-seboolean-validation-order` does: this host carries
`ansible.posix` 2.1.0 under `~/.ansible/collections` (whose acl.py still
imports from the deprecated `ansible.module_utils._text` path, so real
registers a `deprecations` entry) and 2.2.2 in site-packages (which does
not). Pinning the 2.1.0 tree keeps both engines on the same release, so the
recorded `deprecations` entries are the ones krikri's own release table
models.

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6, never from krikri.

One related divergence is deliberately not part of this case: krikri's
Python-repr of a dict value does not escape embedded newlines
(`{{ {'k': "a\nb"} }}` prints a real newline where real prints `\n`), so this
case reports the failure streams as `stdout_lines`/`stderr_lines` lists
instead of the raw `stderr` string. That repr bug is generic and predates
this issue.
