# #3734 - template: vault-encrypted source is copied as vault armor instead of decrypted

Issue: https://github.com/weirdbricks/krikri/issues/3734

Upstream `plugins/action/template.py` reads the template source through
`DataLoader.get_text_file_contents`, which decrypts vault-armored content
(`_decrypt_if_vault_data`) before decoding. krikri's template action read the
raw file with `File.open(src, "rb")`, so a vaulted `t.j2` with a valid
`--vault-password-file` was rendered as the `$ANSIBLE_VAULT;...` armor and
copied to dest verbatim instead of rendering the decrypted plaintext.

The playbook is the issue's repro; `flags.txt` supplies the vault password
file and `templates/t.j2` is vault-encrypted with `ansible-vault encrypt`.
`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.
