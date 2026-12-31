# #3761 - remote_file_exists? uses test -f over SSH

- Issue: https://github.com/weirdbricks/krikri/issues/3761
- Class: engine helper predicate mismatch

**What diverged.** `BasePlugin#remote_file_exists?` used `test -f` on the
SSH branch while the local branch (`LocalExecutor.file_exists?`) answers
`File.exists?`, matching Ansible's `ActionBase._remote_file_exists`
(`test -e`). Controller-side `fetch` therefore reported `File not found`
for an existing non-regular path such as `/dev/null` over SSH, where real
ansible proceeds to read it. The `local-ssh` helper runs ssh's remote
command locally so both engines talk to the same filesystem without a
server; pipelining delivers the module over stdin so no scp/sftp is
needed. `out/target/dev/null` is pre-seeded at the destination with the
same empty content so both engines take the already-present checksum path
and no transfer runs.
