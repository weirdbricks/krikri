# #2759 - import_playbook load refusals swallowed (directory)

- Issue: https://github.com/weirdbricks/krikri/issues/2759

**What diverged.** An `import_playbook:` path that is a directory is
real's read refusal: `[ERROR]: An error occurred while trying to read the
file '<path>': [Errno 21] Is a directory: '<path>'` on STDERR, no Origin,
rc=4. krikri degraded it to a warning plus the generic parse-error block.

**Fixture.** One entry importing the `sub/` directory (the placeholder
file keeps the directory in git; the import target itself is the
directory). `expected.out` and `exit_code.txt` (rc=4) are from real
ansible-core 2.21.6.
