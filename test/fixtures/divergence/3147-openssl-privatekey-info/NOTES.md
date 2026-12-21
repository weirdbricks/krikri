# #3147 - community.crypto.openssl_privatekey_info full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3147
- Class: module result parity, option flags and failure shapes

Audited against ansible-core 2.21.6 + community.crypto 3.1.1 with fixed key
material. Fixes pinned here:

1. DSA keys reported `type: unknown` with empty `public_data`/`private_data`
   instead of `size/p/q/g/y` and private `x` (OpenSSL 3 dumps DSA without any
   "DSA" header). The shared classifier now handles DSA for both the info
   module and the privatekey diff payload.
2. `check_consistency: true` always left `key_is_consistent` as `null`.
   DSA/ECC/Ed25519/Ed448 now answer `true` (and fail on an inconsistent key),
   while RSA, X25519 and X448 warn that consistency cannot be determined with
   the exact cryptography class repr (and leave `key_is_consistent: null`).
3. Key loading now uses the shared libcrypto loader (`Pkey.load_checked`):
   passphrase/parse failures carry community.crypto's exact
   `Wrong passphrase provided ...` / `Wrong or empty passphrase provided ...`
   messages (and no longer include a random temp filename or prompt text).
   The empty-passphrase mismatch is pinned here; the version-specific
   cryptography 50 unparsable-PEM wording is pinned by the integration specs
   (the dev box's cryptography 43 prints a different, older text).
4. A directory path crashed with `Plugin execution failed: read ...` instead
   of the module's `Error while reading private key file from disk: [Errno
   21] Is a directory: '<path>'`.
5. Explicit YAML null `path:`/`content:` now reproduces the module's uncaught
   `TypeError` crash wording (`expected str, bytes or os.PathLike object, not
   NoneType`) instead of treating the value as an empty filename.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.
