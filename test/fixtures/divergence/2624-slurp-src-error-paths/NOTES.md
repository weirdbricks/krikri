# #2624 - slurp: the `src:`/`path:` failure paths diverged from ansible-core

- Issue: https://github.com/weirdbricks/krikri/issues/2624
- Class: output text (the failing task's `[ERROR]` chain and its fatal JSON),
  plus one result-shape gap (the `src:`/`path:` alias pair)
- Found by: a parity review of `plugins/slurp.cr` against ansible-core
  2.21.6's `ansible.builtin.slurp` (`ansible/modules/slurp.py`)

## The stats rows named `slurp`, and what they actually were

The issue was filed from three `kpg_playbook` rows whose module column read
`slurp` (`1.9% divergent share`). None of them was a slurp task: `module` is
the playbook's LEAD module, and every one of those `multi-slurp-*.yml`
playbooks carries a co-task from the same module slice. All three are
attributed in `triage_group` to another module's issue, with the signature
they share with that module's own divergent row:

- `kpg___1795990143` `000015-multi-slurp-happy.yml`, kind `state`, signature
  `state:4ba9223e2ab8` - the same signature as that run's
  `000008-multi-subversion-chaos.yml` row, and issue #2060 (subversion): the
  state diff is the checkout's `.svn/wc.db` sha256, which differs because
  each engine image seeds its own svn repo. Regenerating the run's playbooks
  from its recorded invocation (`--modules
  set_stats,setup,shell,slurp,stat,subversion --count 36
  --chaos-percentage 25 --tasks-per-playbook 2 --seed 1795990143`) reproduces
  `000015-multi-slurp-happy.yml` byte for byte: "Slurp #15.0" plus
  "Subversion #15.1" (`dest: /tmp/kpg-work/svnco`).
- `kpg___1794272922-check` `000025-multi-slurp-happy.yml`, signature
  `2e46dbfd589c` - the check-mode `creates:` shell/handler diff filed as
  #1071 under systemd_service, sharing the signature with that run's
  `000024-multi-systemd_service-chaos.yml` row.
- `kpg___1795084072` `000003-multi-slurp-happy.yml` (signature NULL - the
  generator predates signatures there, and the run has no `triage_group`
  rows): the regenerated playbook's co-task is again a `subversion` checkout
  of `/opt/kpg-fixtures/svnrepo` into `/tmp/kpg-work/svnco`, i.e. #2060's
  shape; the run's other two divergent rows are the `set_stats` playbook's
  own subversion co-task.

Re-running slurp itself on current main does not diverge: the two most recent
production runs (`kpg___1796224621`, `kpg___1796463492`, the latter with
`WrongType on t0:src`) report 12 slurp rows each, all `divergent=false`. A/B
against real 2.21.6 on localhost, in real and in `--check` mode, over
happy/`armor` (true, false, `"yes"`, templated)/`path:`-alias/`~`/int
`src:`/`/dev/null`/loop/symlink-to-file/dangling-symlink/missing-file/
directory/empty-file/binary content, leaves only the shapes listed below -
the `content`/`source`/`encoding` result and the base64 encoding match byte
for byte.

## What DOES diverge, on current main

Slurp's happy path, `armor` (true/false/`"yes"`/templated), the `path:`
alias alone, `~` expansion, an int `src:`, `/dev/null`, loops, a symlink to a
file, a dangling symlink, and the missing-argument / unknown-parameter
argspec failures all match 2.21.6 byte for byte. These five shapes did not:

1. **A symlink loop.** `Dir.exists?(src)`, the pre-check that classified a
   directory, raises ELOOP out of the plugin: the task died with krikri's own
   `Plugin execution failed: Unable to get file info: '<src>': Too many
   levels of symbolic links` instead of slurp's `msg` and its chained
   `[Errno 40]`.
2. **A file used as a path component** (`component/inner.txt`). Crystal
   raises `File::NotFoundError` for ENOTDIR too, so krikri answered
   `File not found: ...` / `[Errno 2] No such file or directory` where real
   takes its generic branch: `Unable to slurp file: {source}` /
   `[Errno 20] Not a directory`.
3. **The generic branch's msg text.** Real slurp's `else` branch is itself a
   bug - `msg = "Unable to slurp file: {source}"` is not an f-string - so
   the fatal JSON carries the literal braces. krikri named the file.
4. **An unreadable directory.** Real opens the path first, so EACCES wins
   over EISDIR ("File is not readable"); the pre-check answered "Source is a
   directory and must be a file" without ever opening it.
5. **Message chaining punctuation.** The `[ERROR]` block joins the module
   msg to CPython's `str(OSError)` through
   `module_utils/_internal/_text_utils.py`'s `concat_message`, which is
   `left.rstrip(". ") + ": " + right`. krikri concatenated verbatim, so
   `src: ""` printed `File not found: : [Errno 2] ...` instead of
   `File not found:: [Errno 2] ...`, and any path ending in a dot (or space)
   kept that dot where real stripped it.
6. **`src:` and `path:` given together.** `AnsibleModule._handle_aliases`
   writes the alias's value over the canonical key and queues
   `Both option src and its alias path are set.`, so real slurps the `path:`
   file and warns (in the registered `warnings` list, and as the deferred
   `[WARNING]` after the recap); krikri slurped the `src:` file, silently.

This case pins 1, 2, 5 and 6 (plus the happy path's `content`/`source`/
`encoding` shape and the `path:` alias) in one transcript. The unreadable
directory (4) cannot be pinned here - root bypasses the mode check, and the
suite runs as root in CI - so `test/integration/slurp_test.cr` covers it
behind a `running_as_root?` skip, together with the ELOOP/ENOTDIR/punctuation
msg + `_ansible_error_detail` pairs.

## Fixture

The failing tasks are slurp's own `src:`/`path:` shapes; the playbook seeds
`work/` itself (`check_mode: false`, explicit `mode:`) because symlinks and
permission bits cannot survive the corpus' case copy. No path outside the
case's scratch copy is touched, and nothing depends on the runner's uid.
