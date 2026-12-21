# #3145 - community.crypto.openssl_csr_info full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3145
- Class: module result parity, option flags and loader error shapes

Audited against ansible-core 2.21.6 + community.crypto 3.1.1 on fixed CSR
fixtures. Fixes pinned here:

1. `authority_cert_issuer` and `authority_cert_serial_number` were always
   `null` even when the Authority Key Identifier extension carried
   GeneralNames and a certificate serial; the shared extension parser now
   decodes both (including `dirName` comma-escaping and reversed RDN order).
2. `ocsp_uri` / `issuer_uri` leaked into the CSR result from the shared AIA
   extension parser, although `openssl_csr_info` has no such return fields
   (only `x509_certificate_info` does).
3. `name_encoding: idna` / `unicode` was ignored: A-labels in SAN, name
   constraints and AKI issuer names now decode to Unicode (and non-ASCII
   labels encode to Punycode) like cryptography's `_adjust_idn`.
4. `otherName` SAN entries were rendered in openssl's text form instead of
   cryptography's `otherName:<oid>;<hex>` form.
5. DSA CSRs reported `public_key_type: unknown` with empty
   `public_key_data` (and private DSA keys lacked `x`); OpenSSL 3's headerless
   DSA dump is now classified as DSA with `size/p/q/g/y`.
6. An invalid CSR signature returned success with `signature_valid: false`;
   the module fails with `CSR signature is invalid!` and the full result
   (the result key order is pinned).
7. CSR loading auto-detected DER input, reported one invented generic parse
   message, and let a directory path escape as a plugin crash. The module
   always calls cryptography's PEM-only loader: DER is `MalformedFraming`,
   non-CSR PEM reports the CSR delimiter message, PEM framing/base64/ASN.1
   errors reproduce the Rust pem/asn1 wordings (including field locations),
   and file read errors reproduce `Error while reading CSR file from disk:
   [Errno N] ...`.
8. Explicit YAML null `path:`/`content:` now follows the module body's
   `One of content and path must be provided` wording.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.
