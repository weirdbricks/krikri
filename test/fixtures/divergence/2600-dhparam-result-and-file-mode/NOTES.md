# #2600 - openssl_dhparam result shape, generated-file mode, check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2600
- Class: native plugin output/state parity (community.crypto.openssl_dhparam)

The issue's two freshest kpg signatures do not reproduce as dhparam
differences at this commit: `104be58c24f1` was kpg's 120s engine timeout
killing real ansible while it generated the default 4096-bit prime (issue
#2361, closed as a harness problem), and `182ab6d752cb` is a divergence in
the follow-up `openssl_privatekey` task of the same playbook (issue #2362).
Reviewing the module end to end against real ansible-core 2.21.6 still
found several real gaps, all pinned here:

1. **Generated file permissions.** Real's `write_file`/`atomic_move` gives
   a NEW destination `0666 & ~umask` (0644 under this case's 022) and
   leaves an EXISTING destination's mode alone; krikri left both at the
   0600 temp-file mode. The case seeds `existing.pem` 0600 and checks
   `generated.pem`'s mode is 0644.
2. **Check mode mutated attributes.** When the params were already valid
   but the requested `mode` differed, real reported `changed: true`
   without chmod-ing the file; krikri applied the chmod. The case runs the
   drift task with `check_mode: true` and stats the file afterwards.
3. **Success result shape.** `dump()` always includes `size`, `filename`
   and `changed`, adds `backup_file` when a backup was taken and
   `dhparams` (the file content, or null when absent) when
   `return_content: true`; a successful `exit_json` has NO `msg` key.
   krikri emitted a `msg`, dropped `dhparams`, and omitted `size`/
   `filename` from absent results.
4. **Backup name.** Ansible's `backup_local` names the file
   `<path>.<pid>.<YYYY-MM-DD@HH:MM:SS>~`; krikri omitted the pid and
   seconds, which also made two backups in one minute collide.
5. **Missing-parent failure.** Real passes `name=base_dir` to `fail_json`,
   so the failure JSON carries a `name` key beside `msg`.
6. **Default-backend PEM format.** cryptography's PKCS#3
   `parameter_bytes` writes only p and g, while OpenSSL's PEM writer adds
   the optional privateValueLength that `DH_generate_parameters_ex`
   leaves on the object. krikri now clears it on the cryptography path
   and keeps it on the explicit `openssl` backend, matching each real
   backend (verified with `openssl asn1parse`).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6, never from krikri.
