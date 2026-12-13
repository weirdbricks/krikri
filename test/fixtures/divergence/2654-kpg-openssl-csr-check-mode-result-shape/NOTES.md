# #2654 - kpg openssl_csr: check mode, result shape, and the extensions it generates

- Issue: https://github.com/weirdbricks/krikri/issues/2654
- Playbook: `000019-multi-openssl_csr-chaos.yml` (krikri-playbook-generator,
  round `kpg___1794776999-check`, the only openssl_csr divergence in the
  five weeks the stats db covers - 1 of 54 rows), class `kpg:openssl_csr`
- Class: check-mode behaviour + registered result shape + extension parity

**Re-established.** The round directory is pruned, so the row cannot be
replayed as-is, and its playbook's openssl_csr task never reached the module
body in a fresh batch: every generated playbook carries a typo'd copy of a
real option (`privatkeey_content`, `authority_cert_issuer_bogus`, ...), which
`ansible-core`'s own argument validation rejects before the module runs, so
the whole transcript is identical on both engines. A fresh 12-task chaos
batch on current `main` (`generate --modules openssl_csr --count 12
--chaos-percentage 40`, `run --modes both --tasks-per-playbook 2
--run-on-podman`) reproduced a playbook-level diff, but it was the
`Delegate vars probe` task (`ansible_delegated_vars` is missing the magic
`ansible_*` keys and the `localhost` hostvars entry) - not openssl_csr, the
same misattribution the round's triage made on #2656.

The module itself diverged live against ansible-core 2.21.6 +
community.crypto 3.1.1 on current `main`, in seven ways, all pinned by this
case:

1. **Check mode validated material Ansible never reads.** The module's
   `needs_regeneration()` returns True without loading the private key when
   there is no request on disk (or one that does not parse), so a `--check`
   run reports `changed` for a missing/unreadable private key, an unusable
   `digest:` and a wrong `privatekey_passphrase:`. krikri generated a
   candidate request first and failed with `The private key ... does not
   exist` (or the CLI's digest error).
2. **`privatekey_content` was refused.** With only `privatekey_content:` the
   plugin answered `state is present but all of the following are missing:
   privatekey_path`; the module loads the key from the content and reports
   `privatekey: null`.
3. **`subjectAltName` dropped the common-name fallback.** `use_common_name_for_san`
   overwrites the module's own `subject_alt_name`, so a task with just
   `common_name:` reports `subjectAltName: ["DNS:<cn>"]`; krikri reported
   `null` while writing the very same SAN into the request.
4. **`diff.before` was never parsed.** The plugin read the *existing
   request's text* as if it were a path, so every result over an existing
   CSR (a second run, an idempotent run, a check run) reported
   `before: {"can_parse_csr": false}` where the module reports the full
   `get_csr_info` payload.
5. **`state: absent` returned a stub.** Real `dump()` is the same
   params-derived shape for both states (`privatekey`, `subject`,
   `subjectAltName`, `keyUsage`, `extendedKeyUsage`, `basicConstraints`,
   `ocspMustStaple`, the two `name_constraints_*` lists, `csr: null` when
   `return_content: true`, and `diff: {before: {}, after: {}}`); krikri
   returned only `filename`/`changed`/`diff`.
6. **Extensions were ignored, not generated.** `name_constraints_permitted`/
   `_excluded`, `create_subject_key_identifier` and `subject_key_identifier`
   were silently dropped from the request (real emits X.509 extensions
   2.5.29.30 / 2.5.29.14, visible in the result's `extensions_by_oid` and
   `name_constraints_*`), and their invalid values did not fail with the
   module's wording (`Cannot parse name constraints permitted "x" (forgot
   "DNS:" prefix?)`, `Cannot parse subject_key_identifier: Non-hexadecimal
   digit found`, `Unknown key usage "x"`, `Unknown basic constraint "x"`,
   `subject_key_identifier cannot be specified if create_subject_key_identifier
   is true`).
7. **A check run mutated the host.** `mode:` on an unchanged request was
   applied for real instead of only being reported as `changed`, so a
   `--check` run chmod'ed the CSR.

**Fixture.** The generated task shapes: a task-level `check_mode: true` call
with an unreadable private key, one create + idempotent re-run (result dumps
for both), an extension-heavy task, a `subject:` "key=value" string, a
`state: absent, return_content: true` call, an unknown key usage, a SAN
string whose second entry carries a space (Ansible's list conversion is a
plain comma split, so ` DNS:b.example.com` is rejected - the plugin used to
strip it and succeed), and `subject_ordered:` both on its own and combined
with a named subject field (which the backend refuses with
`subject_ordered cannot be combined with any other subject field`; the
plugin used to build the combined subject instead). `privatekey.pem` is a throwaway 2048-bit RSA key so
the generated request bytes are deterministic. `env.txt` points at the
pinned collection tree; the inventory pins the interpreter so no
interpreter-discovery warning lands in the results.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.

**Not covered here** (still divergent, same module): the module's
`authority_key_identifier`/`authority_cert_issuer`/`authority_cert_serial_number`
and `crl_distribution_points` extensions are neither generated nor
validated (`Error while parsing CRL distribution point #0: Cannot parse full
name "x" (forgot "DNS:" prefix?)`), and the CLI cannot express an explicit
AKI keyid without hand-assembled DER.
