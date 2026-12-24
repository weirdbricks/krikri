# #3393 - is_keyid removes spaces only, never leading whitespace

- Issue: https://github.com/weirdbricks/krikri/issues/3393
- Found by: code-quality audit of `plugins/rpm_key.cr`, no round repro of its own.
- Task: `rpm_key: key: "\tDEADB33F" state: absent`.

**What diverged.** Ansible's `is_keyid` runs its `(0x)?[0-9a-f]{8}`
`re.match` on `keystr.replace(' ', '')` - literal spaces only, so a leading
tab leaves the match at position 0 false and the key fails as `Not a valid
key <key>`. The plugin called `.strip` first, dropping the tab, treating
the value as a bare key ID and reporting ok/unchanged. The predicate now
removes spaces only.

**Fixture.** `fakebin/rpm`/`rpmkeys` satisfy the module's binary
preconditions; the task fails during key resolution before any rpm call.
`env.txt` sets `PYTHONWARNINGS=ignore::UserWarning` to suppress an
unrelated host cryptography import warning from the recording.
`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.
