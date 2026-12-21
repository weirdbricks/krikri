# #3146 - community.crypto.openssl_privatekey full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3146
- Class: module result parity, idempotency, option flags and failure shapes

Audited against ansible-core 2.21.6 + community.crypto 3.1.1 with fixed key
material. Fixes pinned here:

1. The `fingerprint` dict was emitted in table order instead of cryptography's
   `hashlib.algorithms_guaranteed` set order under the pinned hash seed.
2. Raw (bare) keys had no `fingerprint` at all (new or existing), although the
   module derives it from the loaded key by key length/type; `return_content`
   on a raw key returned undecodable bytes instead of Base64.
3. `state: absent` returned a stub: the module's dump() still reports
   `type`, `size`, `fingerprint` (null), `privatekey` (null with
   `return_content`), `diff: {before: {}, after: {}}`, `filename` and
   `changed`; this also covers a new key creation in check mode with
   `return_content: true` (`privatekey: null`).
4. `fingerprint` is now always present (null when no key can be read).
5. DSA public/private key data was missing from the `diff` payload
   (`public_data.p/q/g/y`, `private_data.x`).
6. DSA key generation failed on OpenSSL 3 because the direct keygen path
   rejects the legacy `dsa_paramgen_bits` control; it now generates the DSA
   parameters first and then the key.
7. Unsupported serialization combinations failed with invented messages or
   silently wrote PKCS#8 for `format: pkcs1`; the module's cryptography
   ValueErrors (`Cryptography backend cannot serialize the private key in the
   required format "<format>"`) and the empty-cipher/encryption rules are
   reproduced. `format_mismatch: convert` now also converts raw keys.
8. File-attribute handling now matches basic.py: `passphrase: ''` is a
   given-but-wrong password (not "no passphrase"), `passphrase: ~` is None,
   check mode reports attribute drift without chmod'ing the file (pinned
   here), a directory destination reports `Error while loading <path> -
   [Errno 21] Is a directory: '<path>'` (pinned here), and directory/gate
   checks run before state dispatch (so `state: absent` sees them too,
   pinned here). The remaining file-attribute failure shapes - chown/chgrp
   syscall failures (whose failure JSON carries the host's uid/gid/owner/
   group/mode stat block) and invalid symbolic modes (`mode must be in octal
   or symbolic form` + `details`) - are covered by the integration specs
   instead of a transcript, since their stat payload is host-specific.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.
