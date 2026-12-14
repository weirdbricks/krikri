# #2781 - an imported play with no `hosts:` is the same whole-run refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2781

**What diverged.** The imported half of the issue: an `import_playbook:`
whose child file holds a play with no `hosts:` must abort the whole run with
`The field 'hosts' is required but was not set.` and the Origin inside the
CHILD file. krikri's import rescue degraded the nested refusal into
`Warning: Failed to import playbook ...` plus `No valid plays found in
playbook`.

**Fixture.** `playbook.yml` imports `child.yml`, which holds the issue's
hostless play verbatim. `expected.out` and `exit_code.txt` (rc=4) are real
ansible-core 2.21.6.
