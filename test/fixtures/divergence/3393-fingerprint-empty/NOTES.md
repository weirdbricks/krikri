# #3393 - an empty `fingerprint: ""` is the one empty fingerprint, not "no fingerprint"

- Issue: https://github.com/weirdbricks/krikri/issues/3393
- Found by: code-quality audit of `plugins/rpm_key.cr`, no round repro of its own.
- Task: `rpm_key: key: <armored public key> fingerprint: "" state: present`.

**What diverged.** Ansible's `check_type_list("")` returns `[""]`, so
`RpmKey.__init__` keeps the empty string in its fingerprint set and the
subset check fails with that set's repr. The plugin used to comma-split,
strip and drop empty elements, so `fingerprint: ""` became no fingerprints
and the key imported. The split now matches Ansible's `value.split(",")`
verbatim (empty elements and whitespace preserved).

**Fixture.** `fakebin/rpm`/`rpmkeys` give the module its `get_bin_path`
preconditions and an empty rpmdb; the key file is a real armored ed25519
key. `env.txt` additionally sets `PYTHONWARNINGS=ignore::UserWarning` so
this host's cryptography package does not prepend an unrelated import
warning to the recording. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.
