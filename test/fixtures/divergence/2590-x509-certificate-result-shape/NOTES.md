# #2590 - x509_certificate result surface and `diff`

- Issue: https://github.com/weirdbricks/krikri/issues/2590
- Playbook: kpg-playbook-generator discovery case for
  `community.crypto.x509_certificate` (round signature group shared with 199
  cases; 6 of them divergent)
- Class: module result parity (`diff`, ownca/absent keys, serial number type,
  check-mode values) and the provider/file error wordings.

kpg runs every generated playbook with `--diff`, so the module's `diff`
result key is printed output, not just a registered value. The plugin never
emitted `diff`, so a changed x509_certificate task printed no diff block and
a registered result had no `diff` key at all.

What diverged, live against ansible-core 2.21.6 + community.crypto 3.1.1:

1. **No `diff`.** `CertificateBackend.dump()` always returns
   `diff: {before, after}`: the existing certificate's info (or `{}` when
   there is no file, `{"can_parse_certificate": false}` when it cannot be
   parsed) and the certificate the module leaves behind. krikri emitted no
   diff, so `--diff` printed nothing and `r.diff` was undefined. 2.21 also
   hoists `diff` ahead of the backend's own keys, right after
   changed/failed.
2. **Missing `ca_cert`/`ca_privatekey`** for provider ownca.
3. **`state: absent` dropped `privatekey`/`csr`** (both null) and the
   `certificate: null` that `return_content: true` adds.
4. **`serial_number` was a hex string** whenever the certificate's serial did
   not fit an Int64 (every real 20-byte serial), where the module reports a
   Python int. krikri now carries it as a big JSON int.
5. **Check mode reported the existing certificate's dates**, and a missing
   `notBefore`/`notAfter`/`serial_number` when nothing existed. The backends'
   dump() check-mode branch reports the resolved timespec and the serial it
   would have used.
6. **Provider/file error wordings and order**: `One of ownca_path and
   ownca_content must be specified for the ownca provider.`, `The private key
   file ... does not exist`, `The CA certificate file ... does not exist`,
   `csr_path or csr_content is required for ownca provider`, the missing
   directory's `name` result key, and the real order (directory, provider
   params, files).
7. **A selfsigned task without `csr_path`** generated a certificate on real
   (an empty CSR is created on the fly) but failed here with `csr_path is
   required`.
8. **`--check` mutated the certificate.** With `mode:` differing from the
   file's, real leaves the file alone and only reports `changed`; krikri
   chmod'd it, exactly what check mode exists to prevent.

Not replayed here: any path that issues a certificate, because its serial,
notBefore/notAfter and fingerprint are random per run (two runs of real
ansible disagree the same way). The fixtures are fixed certificates, so the
unchanged result dumps below are byte-stable and pin the result key surface
including the whole `diff` dict.

Fixture generation (real community.crypto, then `ca.csr` removed):

    openssl_privatekey ca.key (2048)
    openssl_csr        ca.csr  CN="krikri divergence 2590 CA", CA:TRUE
    x509_certificate   ca.crt  selfsigned
    openssl_privatekey leaf.key (2048)
    openssl_csr        leaf.csr CN=leaf.example.com, keyUsage, serverAuth
    x509_certificate   leaf.crt ownca(ca.crt, ca.key)
    x509_certificate   selfsigned.crt selfsigned(leaf.csr, leaf.key)
    x509_certificate   spare.crt     ownca(ca.crt, ca.key)

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.

The committed keys are throwaway fixtures, not secrets. The `--diff`
transcript a *changed* task prints cannot be pinned here: the freshly issued
certificate's serial, notBefore/notAfter and fingerprint are random per run,
so two runs of real ansible disagree on them too. The unchanged result dumps
above pin the same `diff` dict byte for byte, and check mode's result shape
is covered by `test/integration/x509_certificate_test.cr`.
