# #2603 - get_certificate result shape differs from the module's

- Issue: https://github.com/weirdbricks/krikri/issues/2603
- Class: `kpg:get_certificate` review; reproduced with a local TLS endpoint
  against real ansible-core 2.21.6 / community.crypto 3.1.1.
- Task: `community.crypto.get_certificate` against a loopback TLS server
  (the case's own `tls_server.py`, serving a fixed certificate/key pair).

**What diverged.** For a certificate that was fetched successfully, krikri's
result held the wrong values and was missing a key:

- `subject`/`issuer` used the shared x509_certificate_info vocabulary
  (`commonName`) where get_certificate.py calls `cryptography_oid_to_name`
  with `short=True` (`CN`).
- `extensions` was absent: the shared parse only produces
  `extensions_by_oid`, while get_certificate.py builds the
  `[{critical, asn1_data, name}]` list from
  `cryptography_get_extensions_from_cert`.
- `version` reported cryptography's Version (3 for a v3 certificate); the
  module subtracts one to match pyOpenSSL (2).
- `cert` ended with an extra blank line: the PEM block slice was an inclusive
  range that swallowed the END marker's newline and then appended another
  one, where real rebuilds the PEM from the DER.

The fix reshapes the shared helper's dict inside the plugin (the helper keeps
the long-name/extensions_by_oid shape x509_certificate_info needs) and builds
the PEM block without the doubled newline. The same review also made the
option handling match: an unselectable `ciphers` list now fails with the
module's `('No cipher can be selected.',)` text, a `tls_ctx_options` name ssl
does not expose as an int fails with `Failed to determine the numeric value
for <name>` (unwrapped, the way the module's own `fail_json` inside the
connection try reports it), and `starttls: mysql` runs the handshake through
the mysql starttls exchange instead of ignoring the option.

## Corpus fit

The play starts the case's own loopback TLS server on a fixed port, fetches
the certificate from it, dumps the registered result through `to_json` (so
every field, the PEM bytes and their order are pinned), and kills the server.
Both the certificate and its key are fixed files in the case, so the
transcript carries no randomness; `inventory.ini` pins the interpreter to
keep ansible's discovery warning out of the expected output.

Not covered here (the same review found them, they remain open): with
`asn1_base64: false` real fails at the controller while krikri succeeds;
`get_certificate_chain: true` emits `verified_chain`/`unverified_chain` in
real; and the post-connect TLS failure texts (wrong-version-number,
certificate-verify-failed, handshake timeouts) carry the target Python
build's `_ssl.c:<line>`.
