# #3143 - full byte-to-byte community.general.htpasswd audit

- Issue: https://github.com/weirdbricks/krikri/issues/3143
- Class: compatibility audit (community.general 12.5.0, ansible-core 2.21.6)

## What diverged

- Blank-line stripping from main()'s pre-pass is reproduced (including its
  check-mode temp-file branch that leaves the original untouched but runs the
  operation on the stripped content), and does not set `changed`.
- The password file is parsed/rendered like passlib's HtpasswdFile: comments
  and duplicate lines preserved, first duplicate wins, leading whitespace is
  part of the username, malformed lines (`a:b:c` / no colon) fail with
  `malformed htpasswd file (error reading line N)`, CRLF normalizes on save,
  and deleting the last user writes an empty file.
- Removed the ad-hoc openssl hash implementation's divergences: passlib
  itself is used for scheme validation, hashing and verification, so
  des_crypt/bcrypt and the full passlib scheme/error surface match, malformed
  hashes raise passlib's verification errors, uppercase/unknown/null schemes
  produce the real KeyError text, and the plaintext short-hash quirk matches.
- Present/absent ordering once blank lines are handled: context validation
  precedes destination checks; check-mode missing destinations and missing
  users skip hashing exactly like real; None-password errors happen at the
  passlib call real makes.
- Missing path under state=absent warns `<path> does not exist` and reports
  `<user> not present`; invalid UTF-8 crashes as the module crash real prints.
- Alias resolution (`dest`/`destfile`/`username`/`crypt_scheme`/`attr`)
  overwrites canonical keys and emits the "Both option ..." warnings, and
  `password`'s no_log value is censored from results.
- check_file_attrs runs in check mode too (reporting mode/owner drift and the
  missing-path short-circuit), `File.open` creates new files as 0666 & ~umask,
  and Null file-attr values are skipped.

## Fixture

Scratch password files under `pw/` plus symbolically/explicitly exercised
mode, alias and error paths; `umask.txt` pins the new-file creation mode and
`env.txt` pins community.general 12.5.0 (with its module_utils/deps.py).
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
