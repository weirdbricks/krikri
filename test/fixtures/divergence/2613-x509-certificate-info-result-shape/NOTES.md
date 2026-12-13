# #2613 - x509_certificate_info: certificate result shape, names and load errors

- Issue: https://github.com/weirdbricks/krikri/issues/2613
- Playbook: `000001-multi-x509_certificate_info-chaos.yml` /
  `000011-multi-x509_certificate_info-chaos.yml` (krikri-playbook-generator,
  round `kpg___1794789552`), class `kpg:x509_certificate_info`
- Class: module result parity (dict order, SAN values, extra keys) and the
  load-failure messages

**Re-established.** The round directory is pruned, and the row's signature
(`bae6df24fc66`) is the generator's generic plain-`fail_json` diff shape: the
same signature covers 61 rows across 9 unrelated modules in the stats db, so
it names no module-specific cause. The generated task shapes for this module
are reproduced against the generator's own fixture certificate
(`/opt/kpg-fixtures/cert.pem`, a CA:TRUE cert with SAN, SKI and AKI) plus the
option permutations chaos can produce (typo/hallucinated `valid_at`,
`name_encoding` and `select_crypto_backend`, path/content violations, wrong
`path` types, invalid timespecs). Those are byte-identical at HEAD.

What did diverge, live against ansible-core 2.21.6 + community.crypto 3.1.1:

1. **A non-ASCII subject/issuer crashed the plugin.** `openssl x509
   -nameopt lname` prints DN values as raw Latin-1 bytes, so a `CN=täst...`
   certificate produced invalid UTF-8 and the name-splitting regex raised
   `Plugin execution failed: Regex match error: UTF-8 error: byte 2 top bits
   not 0x80` instead of the module's result. `-nameopt lname,utf8` makes
   openssl emit the UTF-8 cryptography hands the module.
2. **`name_constraints_*` leaked into the result.** cryptography's certificate
   `get_info` has no name-constraints getter (only `csr_info`'s backend does),
   but the shared parse decoded `X509v3 Name Constraints` into those keys, so a
   certificate carrying the extension reported three keys the module never
   emits.
3. **`otherName` SAN entries used openssl's text form.**
   `cryptography_decode_name` renders them `otherName:<oid>;<hex of the value
   TLV>`; the plugin passed openssl's decoded `othername: UPN:user@example.com`
   through. The SAN extension's DER (already parsed for `extensions_by_oid`)
   now supplies the type-id and value bytes.
4. **Fingerprint dict order.** `hashlib.algorithms_guaranteed` is a Python set,
   so the module's `fingerprints`/`public_key_fingerprints` dicts are emitted
   in set-iteration order. Under `PYTHONHASHSEED=0` - the seed the benchmark
   harnesses and this corpus pin - that order is reproducible and was
   different from the plugin's table order. The shared helper now reproduces
   the set order when the seed is pinned, and keeps the table order otherwise
   (with any other seed two real runs disagree with each other).
5. **Unparsable input reported one invented message.** The module reports
   cryptography's own loader error, not a generic text:
   `Unable to load PEM file. ... MalformedFraming` for content without PEM
   framing, `Valid PEM but no BEGIN CERTIFICATE/END CERTIFICATE delimiters. Are
   you sure this is a certificate?` for a PEM of another type, and
   `[Cannot parse DER certificate: ]error parsing asn1 value: ParseError { ... }`
   for an ASN.1 frame error (the non-PEM `path:` route prefixes it). The
   plugin now classifies the input the way cryptography/the Rust asn1 crate do.
   Not reproduced: base64-body errors (`InvalidData(InvalidByte/InvalidPadding)`)
   and schema-level ASN.1 errors past the outermost frame - those keep the old
   generic text.

**Not covered here** (still divergent, same module): the other certificate
fields the openssl-text backend cannot decode (dirName SAN entries,
`authority_cert_issuer`/`authority_cert_serial_number` populated forms), and
the `expired`/`valid_at` timezone behaviour when the harness runs outside UTC.

**Fixture.** `cert.pem` is a fixed self-signed certificate carrying
keyUsage/EKU (critical), basicConstraints with pathlen, SAN with DNS/IP/email/
URI/otherName, SKI/AKI, AIA, TLS feature (must-staple), name constraints,
certificate policies and an unknown extension; `utf8.pem` is a fixed
certificate with a UTF-8 `CN`/`O`; `privatekey.pem` is a throwaway key used as
a wrong-type PEM path; `garbage.bin` and `empty.pem` are the non-PEM/empty
inputs. `env.txt` points at the pinned collection tree and the inventory pins
the interpreter so no interpreter-discovery warning lands in the transcript.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.
