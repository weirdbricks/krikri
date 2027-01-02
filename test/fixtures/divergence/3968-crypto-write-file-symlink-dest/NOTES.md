# #3968 - crypto_write_file: keep_dest_attrs skips symlink dests

- Issue: https://github.com/weirdbricks/krikri/issues/3968
- Seen in: `community.crypto.openssl_dhparam` writing over a symlink dest
- Class: output gap (file mode after atomic_move)

**What diverged.** `CryptoWriteFile.keep_dest_attrs` returned early when the
destination was a symlink, and otherwise read the mode with `lstat`. Real
`AnsibleModule.atomic_move` uses `os.path.exists`/`os.stat`/`shutil.copystat`,
which follow the symlink, so it copies the symlink target's 0644 mode onto the
staged file before the rename replaces the link with a regular file. krikri
left the staged temp's 0600 mode, so the new regular file came out 0600.

**Fix.** `keep_dest_attrs` now follows a symlink dest and copies the target's
owner/group and full mode via `stat`.

**Fixture.** The issue's minimal playbook adapted to `playbook_dir` paths;
`collections/` is the same minimal community.crypto subset as issue #3791.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
