# #3965 - atomic_move crash wording uses raw paths instead of Python !r repr

- Issue: https://github.com/weirdbricks/krikri/issues/3965
- Module: `community.crypto.openssl_privatekey` (shared
  `CryptoWriteFile` / `AnsibleModule.atomic_move` wording)
- Real: `basic.py` formats every interpolated path in the atomic_move crash
  messages with `{path!r}`, so a destination directory containing an
  apostrophe (`a'b`) is double-quoted:
  `The destination directory "<dir>" is not writable by the current user.`
- krikri interpolated the raw path inside single quotes:
  `The destination directory '<dir>' ...`, which broke quoting whenever the
  path itself contained `'`.
- The same raw-path interpolation affected the `Could not replace`,
  `Failed to replace`, `Unable to make ... failed final rename`, and
  destination-directory wording in `base_plugin` and every plugin's
  atomic_move ladder; all now use Python repr (`PythonRepr.string` for
  str paths, `FileAttrs.python_bytes_repr` for bytes paths).
