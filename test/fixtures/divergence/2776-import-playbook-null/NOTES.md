# #2776 - a null import_playbook value is the required-field refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2776

**What diverged.** real's PlaybookInclude post_validate sees the field
unset and refuses with "The field 'import_playbook' is required but was
not set.", the Origin pointing at the entry mapping's first key, rc=4.
krikri did not recognise a key-only entry as an import at all and parsed
it as a malformed play.

**Fixture.** `- import_playbook:` with no value. `expected.out` and
`exit_code.txt` (rc=4) are real ansible-core 2.21.6.
