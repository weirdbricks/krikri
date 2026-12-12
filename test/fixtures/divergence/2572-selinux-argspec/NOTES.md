# #2572 - selinux: argument validation

- Issue: https://github.com/weirdbricks/krikri/issues/2572
- Class: output gap in `ansible.posix.selinux`'s argument surface

**What diverged.** Self-derived audit against the pinned
ansible.posix.selinux 2.1.0 module body on ansible-core 2.21.6 (this
host has real libselinux bindings, so the import gate passes the same
way in both engines; the gate itself is pinned by the kpg34 sweep).
The plugin's own state validation was dead code behind the argspec
validator, but one shape still differed: `update_kernel_param: 0`
(native int). Real's `convert_bool.boolean()` accepts a Python int
0/1, so the task reached the config-file check; krikri's bool checker
rejected every native int with the "not a valid boolean" wording.
The fix is engine-wide in `ArgspecValidator#bool_type_error` (native
0/1 and 0.0/1.0 convert; 2 and marked bigints report their digits),
pinned by `test/unit/argspec_validation_test.cr`.

Everything else in the battery already matched (missing/bad/null/
dict/int `state:`, unsupported parameters, bool-beats-choice order,
missing configfile). The dumps select fields instead of dumping the
whole registered dict, so the case pins wording and verdicts without
depending on the shared ResultShape key-order model.

`expected.out` was captured from real ansible-playbook 2.21.6 via
`bin/krikri-capture-case`.
