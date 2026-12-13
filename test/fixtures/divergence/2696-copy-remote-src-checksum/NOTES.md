# #2696 - copy: remote_src with an already-matching dest skips checksum validation

- Issue: https://github.com/weirdbricks/krikri/issues/2696
- Playbook: hand-written repro against ansible-core 2.21.6 on this host

**What diverged.** With `remote_src: true`, a destination that already held
the source's content took krikri's equal-content return before the
user-supplied `checksum:` was ever checked, so a WRONG checksum - or a
correct one given with an `sha1:` prefix, which real compares as a raw
string - reported `ok`/changed=0. Real runs the copy module for every
`remote_src` task (its action plugin hands it straight through, with no
checksum shortcut) and that module validates `checksum` against the source
hash before any dest or idempotency logic:

```
fatal: [localhost]: FAILED! => {"changed": false, "checksum": "<actual>",
 "expected_checksum": "<given>", "msg": "Copied file does not match the
 expected checksum. Transfer failed."}
```

The same early exit also hid the failure on a `force: false` dest, and in
`--check` mode, because real's validation precedes both.

**What stayed correct.** Equal content with the MATCHING checksum is `ok` in
both engines, and so is a local-src (non-`remote_src`) equal-content copy
with a wrong checksum: real's action plugin answers that one from the file
module, which drops the user's checksum entirely. The last task pins that
control.

**Fix.** `plugins/copy.cr`'s `handle_file_copy` now runs copy.py's checksum
comparison (shared with the write path as `expected_checksum_param` /
`checksum_mismatch_failure`) right after it hashes the source and before
the `force`/equal-content/check-mode branches, gated on `remote_src` - the
only flow whose module always sees the user's checksum.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
