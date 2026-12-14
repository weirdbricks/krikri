# #2781 - a play with no `hosts:` is a whole-run required-field refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2781

**What diverged.** ansible-core's `Play.post_validate` refuses a play that
leaves `hosts` unset with `The field 'hosts' is required but was not set.`,
the Origin pointing at the play mapping's first key, and the playbook load
aborts the whole run with parser-error rc=4. krikri's generic per-play rescue
turned the same play into `Warning: Failed to parse play 1: ...`,
dropped it, and then aborted with `No valid plays found in playbook`.

**Fixture.** The issue's play verbatim, as `playbook.yml`. `inventory.ini`
keeps real's "No inventory was parsed" warning pair out of the transcript:
the refusal happens before any host pattern is resolved, so the inventory
pins nothing that the case depends on. `expected.out` and `exit_code.txt`
(rc=4) are real ansible-core 2.21.6.
