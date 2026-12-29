# #3616 - extra-vars @file vault decryption and ~ expansion

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Class: CLI extra-vars file loading

**What diverged.** `-e @file` parsed the file's raw text without consulting
the vault, so a whole-file encrypted extra-vars file failed YAML parsing and
an inline `!vault` value stayed an armored string instead of decrypting.
Real ansible-core 2.21.6 decrypts the file through its DataLoader before
parsing and resolves each value through the vault, the same as role and
inventory vars files. The `@file` path also goes through
`os.path.expanduser`, so `@~/extra.yml` reads from the home directory.

The case uses `--vault-password-file=pass.txt`, one whole-file encrypted
`vault_extra.yml`, one `!vault`-tagged `inline_vault_extra.yml`, and a
`home/extra.yml` reached through `@~/extra.yml`. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
