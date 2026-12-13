# #2583 - ansible.builtin.fetch diverges from ansible-core 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/2583

**What diverged.** Auditing `ansible.builtin.fetch` against the real action
plugin/module (2.21.6) found the port had been verified against 2.19.11 and
missed 2.21's reshaped results, plus several shapes it had never matched:

1. 2.21 added `file` to the CHANGED result dict (2.19 did not), and
   `checksum` is the local digest written back, not a copy of
   `remote_checksum`.
2. A directory src failed with "remote path is a directory, not a file" -
   not fetch.py's "remote file is a directory, fetch cannot work on
   directories" - carried a `file` key real never emits, always failed
   even under `fail_on_missing: false`, and rendered as a "Module failed."
   block instead of "Action failed.".
3. `flat: true` with a dest that is an existing directory (no trailing
   slash) was not guarded: krikri tried to copy over the directory
   ("Plugin execution failed: read (...) Is a directory") where real
   raises "dest is an existing directory, use a trailing slash ...".
4. `flat: true` with a dest ending in `/` whose calculated
   dest/<basename> is an existing directory was not guarded either (real:
   "calculated dest '<dest>' is an existing directory ...").
5. A YAML LIST or DICT `src:`/`dest:` was comma-joined / JSON-stringified
   into a path; real's `isinstance(..., str)` checks fail with
   "Invalid type supplied for source/dest option, it must be a string".
6. An unreadable src was a generic plugin crash; real's stat skips the
   checksum and slurp reports "File is not readable: <src>" (and with
   `fail_on_missing: false` the result is `file` + `changed` only, with NO
   msg at all).
7. A src whose parent directory is unsearchable is stat's own failure
   ("Failed to get information on remote file (<src>): Permission
   denied") carrying a `file` key - krikri reported it as a missing file.
8. The post-transfer re-hash was missing: a dest the copy cannot
   reproduce (a symlink to /dev/null) fails with "checksum mismatch"
   (Action-failed block, md5sum/file/dest/remote_md5sum/checksum/
   remote_checksum) and still succeeds under `validate_checksum: false`,
   reporting the LOCAL digest as `checksum`.
9. The dest-dir creation failure used Crystal's wording; real's
   AnsibleError is "Task failed: Unable to create local directories
   '<dir>': [Errno 20] Not a directory: b'<path>'" with no `file` key.
10. An existing but UNREADABLE dest is secure_hash's AnsibleError
    ("Error while accessing the file '<dest>': [Errno 13] ...") raised
    before any transfer; krikri crashed in its own copy.
11. An existing but UNWRITABLE dest is local.py's put_file AnsibleError
    ("Failed to transfer file to '<dest>': [Errno 13] ... b'<dest>'");
    krikri reported a generic "Plugin execution failed" instead.

`fetch_test.cr` and `fetch_dest_dir_failure_test.cr` pin the in-process
shapes; this case pins the whole transcript.

**Fixture.** `playbook.yml` runs one task per divergence against localhost,
staging its input files (including the mode-000 file/dir and the /dev/null
symlink) in its own scratch tree. The unreadable/unsearchable cases assume
the non-root corpus user - root can read both.

**Known residue (not reproduced here).**

- `fetch:` with `become: true` skips stat entirely and always slurps the
  source (fetch.py's `if not self._connection.become`); krikri always
  stats, so a fetched unreadable-but-slurpable-as-root file would report
  different checksum provenance. Verifying it needs a real become host.
- A src escaping dest through `..` is REJECTED by krikri (the containment
  guard upstream added for CVE-2019-3828 but which compares `dest` to
  itself and never fires in 2.21.6, so real writes through the escaped
  path). This is a deliberate security deviation, not a parity bug.
- `~` src expansion depends on the target's shell (`echo ~<remote_user>`);
  the resulting home path is machine-specific and is pinned by
  `test/unit/fetch_result_shapes_test.cr` instead.
