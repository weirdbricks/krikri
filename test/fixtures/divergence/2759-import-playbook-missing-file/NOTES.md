# #2759 - import_playbook load refusals swallowed (missing file)

- Issue: https://github.com/weirdbricks/krikri/issues/2759

**What diverged.** real's loader refuses the whole run for an
`import_playbook:` target it cannot find: `[ERROR]: Unable to retrieve
file contents. ...` on STDERR, no Origin block, rc=1. krikri printed
`Warning: Failed to import playbook ...` plus the generic
`Error parsing playbook / No valid plays found` block at rc=4.

**Fixture.** One entry importing `nope.yml`. `expected.out` and
`exit_code.txt` (rc=1) are from real ansible-core 2.21.6.
