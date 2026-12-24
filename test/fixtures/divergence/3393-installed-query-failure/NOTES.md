# #3393 - a failing installed-key description query is fail_json(stderr)

- Issue: https://github.com/weirdbricks/krikri/issues/3393
- Found by: code-quality audit of `plugins/rpm_key.cr`, no round repro of its own.
- Task: `rpm_key: key: "DEADB33F" state: absent` with `rpm -q gpg-pubkey`
  succeeding but `rpm -q gpg-pubkey --qf '%{description}'` exiting 1.

**What diverged.** Ansible's `get_installed_keys` runs the `--qf` query
through `execute_command`, whose rc != 0 is `fail_json(msg=stderr)`. The
plugin returned an empty installed-key list instead, so `state=absent`
reported ok/unchanged where real ansible failed. Installed-key enumeration
now returns the query failure as the task's failure.

**Fixture.** `fakebin/rpm` answers the plain existence probe and fails the
description query with stderr `rpmdb query failed`. `env.txt` sets
`PYTHONWARNINGS=ignore::UserWarning` to suppress an unrelated host
cryptography import warning from the recording. `expected.out` was
captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`.
