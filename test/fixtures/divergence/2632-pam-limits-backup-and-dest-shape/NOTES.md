# #2632 - pam_limits: check-mode backup, backup_file shape, dest expansion, nice value parsing

- Issue: https://github.com/weirdbricks/krikri/issues/2632
- Module: `community.general.pam_limits` (round target community.general
  12.5.0, ansible-core 2.21.6)
- Class: check-mode host state, registered result shape, argument handling

**The recorded rows were misattributed.** The three `pam_limits` rows the
stats DB flagged all come from one round (`kpg___1794833367`,
`000015-multi-pam_limits-chaos.yml` twice and
`000028-multi-pam_limits-happy.yml`). Two carry signature `211439763513`,
whose diff (issue #1381) is the nsupdate task of the same multi-task
playbook: `DNS server error: (Timeout)` vs real's
`Task failed: Module failed.`; the pam_limits task in that transcript is
identical on both engines. The third carries `98eff45eb226`, which is
`SHA256("ansible:[ERROR]: Task failed: Module failed: Failed to create
DNS record (rc: N)")[0,12]` - nsupdate's DNS rc line (issue #1378) - so
that playbook's second task was a happy nsupdate, not its lead
pam_limits task. `kpg_playbook.module` is the playbook's LEAD module, so
all three rows were attributed to pam_limits by construction and
`triage_group` files both signatures under `kpg:nsupdate`. Both nsupdate
fixes landed hours after the round (`5836d04a0` 0.9.2802, `1bdd1c440`
0.9.2803) and a fresh pam_limits-only batch on current main shows no
pam_limits divergence.

**What the review still found (all live-verified against real 2.21.6).**
The recorded rows are nsupdate, but the module body had four real parity
gaps, none reachable by the generator's playbook shapes:

1. `backup: true` in check mode wrote the backup. Real's
   `AnsibleModule.backup_local()` only calls `preserved_copy` when
   `not self.check_mode`, so a `--check` run computes the name but
   leaves no file; krikri copied unconditionally - a check-mode host
   mutation.
2. `backup: true` with a dest that does not exist returned no
   `backup_file` key at all. Real's `if backup: backup_file =
   module.backup_local(dest)` runs anyway, `backup_local` returns `''`
   for a missing file, and `res_args["backup_file"] = ''` is emitted. A
   registered result therefore has `backup_file is defined` true and
   the value empty; krikri deleted the key whenever no copy was made.
3. A `dest:` beginning with `~` was expanded. Real's argument_spec
   declares `dest` as `type="str"` (not `path`), and only a `path`
   param is `expanduser()`ed, so real's `os.path.isdir("~")` fails the
   directory check (`directory ~ is not writable (...)`) while krikri
   created the file in the real home and reported changed.
4. A `dest:` that exists but is not a regular file (a directory) was
   read by krikri before the write, crashing the plugin with
   `Plugin execution failed: read (<path>): Is a directory`. Real's
   `os.path.isfile()` is false there, so `lines = []` and the file is
   never read: in check mode real succeeds (changed, msg, diff) and in a
   real run its `open(path, 'a')` raises, which AnsibleModule's crash
   handler reports as
   `Task failed: Module failed: [Errno 21] Is a directory: '<path>'`.
   Krikri now skips the read for a non-regular dest, reports the same
   crash for the real write and succeeds in check mode.
5. `_assert_is_valid_value`'s `nice`/`priority` branch calls Python's
   `int(value)`, which accepts surrounding whitespace, an optional sign
   and single underscores between digits (`int(' 5') == 5`). A value
   templated to `' 5'` was valid for real and rejected by krikri's
   `\A[+-]?\d+\z`. Real then writes the raw padded value into the line
   (`*\tsoft\tnice\t 5\n`), which the fix preserves.

Also fixed: a new dest now lands at `0666 & ~umask` (real's
`atomic_move()` chmods a creating move that way) instead of Crystal
`File.write`'s fixed `0644`. That one is umask-dependent, so it is
pinned by `test/integration/pam_limits_test.cr` under `umask 002`/`022`
rather than by this transcript. The same spec file pins the check-mode
backup, the empty `backup_file`, the literal `~` and the padded nice
value at plugin level as well.

**Remaining gap found by the review, not fixed here.** A directory dest
*with `backup: true`* still differs: real calls `backup_local()`
before reading, `preserved_copy()` on the directory raises, and the
module crash reads `Could not make backup of '<dest>' to
'<dest>.<pid>.<stamp>~'.` (a per-run name). krikri skips the copy and
reports the `[Errno 21]` write crash instead. It is a malformed-input
path (a backup of a non-file) and its wording embeds the run's own
backup name, so it cannot be pinned in this transcript.

**Fixture.** Hand-written for the reason the pamd review's case was
(issue #2649): the generated playbooks register the result but never
print it, and their dest is a random relative word, so none of these
shapes appears in a kpg transcript. The limits file is seeded by the
play itself (task-level `check_mode: false`, explicit `mode:`) so the
transcript never depends on the harness umask. The backup name carries
the module pid and wall clock, so only the backup COUNT and
`backup_file is defined`/empty are printed, never the name.
`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6.
