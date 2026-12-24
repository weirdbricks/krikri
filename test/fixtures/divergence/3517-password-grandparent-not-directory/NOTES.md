# 3517 - password lookup swallowed a failed write

- Issue: https://github.com/weirdbricks/krikri/issues/3517

## What diverged

`password_write_file` (src/krikri/lookup_plugins.cr) had a bare `rescue`
with an empty body, so a password file that could not be created was
dropped silently and the lookup returned a password that was never
stored. ansible-core 2.21.6 has no catch: the lookup first creates its
lockfile beside the password file (the directory chain is made with
`makedirs_safe`), and that step fails with an OSError the task reports.

## What this case pins

The parent-is-a-file shape, through a grandparent: `blocker` is a
regular file and the password path is `<playbook_dir>/blocker/sub/pw.txt`
(absolute, because a relative password path resolves against krikri's
working directory while ansible resolves it against the playbook
directory - a separate, pre-existing difference this case does not pin). `makedirs`
fails on `blocker/sub` before any lockfile is made, so the failure text
has no hash in it and is the same in every scratch directory. The
direct-parent shape (`blocker/pw.txt`) names the lockfile by the sha1 of
the absolute path, which differs per scratch directory, so it is pinned
by a unit test instead (test/unit/password_lookup_storage_test.cr). The
unwritable-directory shape needs a non-root user to fail, so it is unit
tested by its text too; root ignores directory permissions.
