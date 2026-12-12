# #2558 - openssl_publickey_info load shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2558
- Class: krikri `plugins/openssl_publickey_info.cr` (community.crypto
  `openssl_publickey_info`)

**Verified against real ansible-playbook 2.21.6 + community.crypto 3.1.1**
with `bin/krikri-capture-case`. The kpg round directories that showed the
6.8% divergent share are pruned, so this case pins the module's whole load
surface instead of one generated playbook: the key types its RETURN
documents (RSA, EC, DSA) plus every input that is NOT a PEM public key, and
the two file-read errors.

What diverged at the start of the branch (all reproduced locally, real vs
`./bin/krikri-playbook`, same transcript comparison):

- The plugin used `File::Info.readable?` as its only read gate, so a
  directory or an unreadable file came back as `[Errno 2] No such file or
  directory`, and a directory raised out of the plugin
  (`Plugin execution failed: read (...): Is a directory`, losing the
  `can_load_key`/`can_parse_key`/`key_is_consistent` keys).
- The plugin parsed the file with `openssl pkey -pubin`, which is more
  permissive than the module's backend. The real backend is
  cryptography's `load_pem_public_key`: it reads ONLY the first PEM block
  and only the `PUBLIC KEY` / `RSA PUBLIC KEY` tags. So a private key, a
  certificate, a DER file or an OpenSSH public key FAILS in real while
  krikri happily reported the public half.
- Every load failure printed the invented `Unable to parse the public key`.
  Real prints `Error while deserializing key: <cryptography ValueError>`:
  the Rust `pem` crate's `MalformedFraming` / `MissingBeginTag` /
  `MissingEndTag` / `MismatchedTags(...)` for broken framing, `Valid PEM but
  no BEGIN PUBLIC KEY/END PUBLIC KEY delimiters. Are you sure this is a
  public key?` for a well-formed block under another tag, and
  `Could not deserialize key data. ... Details: ASN.1 parsing error: ...`
  for a public-key block whose DER does not decode.
- DSA keys reported `type: unknown` with an empty `public_data` (OpenSSL 3
  has no `DSA Public-Key` header for the shared classifier to key on), where
  real reports `DSA` with `size`/`p`/`q`/`g`/`y`. Two things were wrong:
  the shared classifier deliberately stops at the type for DSA, and
  `X509CertInfo.hex_block_after`'s hex-line test used `[0-9a-fA-f]`, whose
  second range `A-f` also spans every uppercase letter - so DSA's `P:`/`Q:`/
  `G:` label lines read as hex and were appended to the block above them.

The report's 14/205 rows were generated before #2661 landed (the module's
`format` parameter is not in its argument_spec, and kpg's overrides feed it,
so most of those rows were argument-validation failures); the load-path
divergences above reproduce at HEAD regardless.

Remaining, deliberately not reproduced: cryptography's base64 errors
(`InvalidData(InvalidByte(pos, byte))` etc.) and the ASN.1 schema errors
below the outer SEQUENCE frame (`Details:` keeps the bare
`Could not deserialize key data.` text for those). A public key with
explicit EC parameters is likewise still accepted here where cryptography
refuses it.
