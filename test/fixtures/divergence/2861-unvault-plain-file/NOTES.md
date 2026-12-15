# #2861 - unvault lookup refuses a non-vaulted file when no vault password is set

- Issue: https://github.com/weirdbricks/krikri/issues/2861
- Class: missing result from a lookup.

## What diverged

Real's `unvault` lookup only reads the controller-side file
(`get_text_file_contents`) and hands back its text; a file that is not
vault-armored needs no secret at all. krikri required a vault password up
front and answered the "undefined" sentinel otherwise, so
`lookup('unvault', 'files/plain.yml')` rendered nothing where real renders
`plain\n`.

## What this fix reproduces

Both lookup arms read the file, decrypt only when the content is an
armored vault envelope, and return the text verbatim (no chomp - real keeps
the trailing newline) otherwise.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
