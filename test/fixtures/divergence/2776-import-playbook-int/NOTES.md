# #2776 - a non-string scalar import_playbook value is coerced

- Issue: https://github.com/weirdbricks/krikri/issues/2776

**What diverged.** real's `isa='string'` validation runs `to_text` over a
non-string scalar, so `import_playbook: 42` becomes the path `42` and the
run then fails to open `<playbook dir>/42` with "Unable to retrieve file
contents..." (rc=1). krikri rejected the entry as a malformed play
("'import_playbook' is not a valid attribute for a Play", rc=4).

**Fixture.** `- import_playbook: 42`. `expected.out` and `exit_code.txt`
(rc=1) are real ansible-core 2.21.6.
