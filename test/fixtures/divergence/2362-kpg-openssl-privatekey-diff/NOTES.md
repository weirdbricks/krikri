# #2362 - kpg openssl_privatekey: the `--diff` block the module always builds

- Issue: https://github.com/weirdbricks/krikri/issues/2362
- Module: `community.crypto.openssl_privatekey` (kpg playbook
  `000035-multi-openssl_dhparam-chaos`, task `Openssl_privatekey #35.1`)
- Class: missing output (the `--- before` / `+++ after` block under `--diff`)

**What diverged.** The kpg playbook's destination is
`/tmp/kpg-work/readonly/dest.txt`, the fixture tree's read-only directory
seeded with the plain text `kpg read-only dest`. The task carries
`force: false`, `passphrase:` and `regenerate: full_idempotence`, so real
`community.crypto.openssl_privatekey` cannot read that file as a key, reports
`can_parse_key: false`, and regenerates - then prints the diff it builds on
every success run (`PrivateKeyBackend#dump` puts `get_privatekey_info` dumps of
the old and the new key material under `diff.before` / `diff.after`, and the
callback renders them as sorted 4-space JSON through difflib). krikri's plugin
wrote the key but attached no `diff` at all, so its `--diff` output lost the
whole block:

    TASK [Openssl_privatekey #35.1] ***
    --- before
    +++ after
    @@ -1,4 +1,14 @@
     {
    -    "can_parse_key": false,
    -    "key_is_consistent": null
    +    "can_parse_key": true,
    ...

**Fixture.** The task is the round's own, adapted to the case's scratch tree
(`playbook.yml` seeds the destination, `path:` points at it) and pinned to the
one key shape whose two diff sides are deterministic: the round's regenerated
RSA key is random per run (modulus, public key, fingerprint), so nothing about
its `after` side can be recorded. An Ed25519 key written as `format: raw`
gives a deterministic pair instead - the seed's fixed key facts on the `before`
side, and on the `after` side the bare key material, which the module cannot
parse back as a key and therefore reports as `can_parse_key: false`, the same
two-field dict the round's `before` side shows. `--diff` is in `flags.txt`;
`expected.out` was captured from pinned real ansible-core 2.21.6 with
`bin/krikri-capture-case`.

**Coverage.** `test/integration/openssl_privatekey_test.cr` pins the wire
result directly: the unparsable `before` dict, the full `after` dict of a
regenerated RSA key, an identical pair on a no-op run, and the empty pair a
`state=absent` run reports.
