# #2024 - pacifica.ansible_certinfra: community.crypto's cryptography gate

- Issue: https://github.com/weirdbricks/krikri/issues/2024
- Role: `pacifica.ansible_certinfra` (round round29932187, ubuntu, cold+warm)
- Class: behavioural (exit code): Ansible failed the role's first task,
  krikri reported it changed and ran the whole play.

**What diverged.** The role installs only the `openssl` package, never
Python's `cryptography`, and the round's ubuntu reference host discovers
`/usr/bin/python3.12`, which has no `cryptography`. Every community.crypto
module builds its backend through `assert_required_cryptography_version`,
so real fails `Generate an OpenSSL private key ROOT` with
`Failed to import the required Python library (cryptography >= 3.3)` and
exits 2; krikri's native plugin does not need the library and generated the
key instead. The fix reproduces that gate in krikri's `openssl_privatekey`
plugin, the task this round stopped at.

**Fixture.** The role's `tasks/rootca.yml` first task verbatim, with the
role's `root_ca_key_path` resolved under the case's scratch tree via
`playbook_dir` (the corpus may only write there).

`inventory.ini` pins `ansible_python_interpreter=./case-python`, a wrapper
that puts the case directory first on `PYTHONPATH`. The directory ships a
stub `cryptography` package reporting `__version__ = "3.2"`, i.e. below the
collection's 3.3 floor. That selects the collection's *too old version*
branch rather than the missing-library branch: it is the same
`assert_required_cryptography_version` gate the round hit, but its message
names the library's own file (inside `<WORK>`) instead of the machine's
hostname, so the recording replays on any host. Without the fix krikri
ignores the stub and reports the key changed.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
