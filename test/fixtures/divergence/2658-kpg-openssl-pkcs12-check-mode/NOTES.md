# #2658 - openssl_pkcs12 in check mode: its check() is not a validation pass

- Issue: https://github.com/weirdbricks/krikri/issues/2658
- Module: `community.crypto.openssl_pkcs12` (kpg schema-fuzz playbook
  `000001-multi-openssl_pkcs12-chaos.yml`, round `kpg___1794788058-check`,
  signature `38fe347f7ac9`)
- Class: output gap (extra/missing result keys, wrong failure point, wrong
  error wording)

**What diverged.** The round's row only reproduced in `--check`; the same
playbook's real-mode row was clean. That asymmetry is the real module's
`Pkcs.check()`: in check mode it returns "changed" from the module's
state/attribute tail and never reads `src:`, never parses the key or
certificate CONTENT, and its result comes from `dump()` alone - while
krikri validated the key material there and added a `mode` key that real
check-mode output never carries. A live differential against
ansible-core 2.21.6 + community.crypto 3.1.1 on this box found six
distinct divergences in that one playbook shape:

1. a check-mode export returned `mode` (`"mode": "0400"`); real's
   check-mode exit builds `dump()` and stops, so no `mode` at all.
2. `privatekey_content` naming a non-key (the generator's chaos slot)
   failed with krikri's own `Failed to create PKCS12 (does the key match
   the certificate?)`; real reports `changed` - with no archive on disk
   it never parses the key.
3. an `other_certificates` entry pointing at a directory (the work tree's
   `sub`) passed silently; real's backend constructor opens and parses
   those entries before `main()`'s try, so it is an unhandled
   `[Errno 21] Is a directory: '<path>'`.
4. an `other_certificates` entry pointing at a plain-text file: same
   constructor path, real fails with cryptography's
   `Unable to load PEM file. ... MalformedFraming`.
5. `return_content: true` on an archive that does not exist yet dropped
   the `pkcs12` key; real's `dump()` always carries it (`null`).
6. `action: parse` with a missing `src:` failed in check mode where real
   reports `changed` (nothing reads `src` unless both files exist).

Real-mode shapes are pinned too, since the same fix touches them: an
unchanged export DOES carry `mode` (krikri dropped it), a
`privatekey_content` export carries no `privatekey_path` key at all
(krikri leaked its temp file path), a key that does not match the
certificate is a module crash with `Certificate public key and provided
private key do not match` (krikri had an invented message), a directory
under `path:` fails with the quoted `The directory '<dir>' does not exist
or the path is not a directory` PLUS a `name:` key, a parse of a missing
archive is `[Errno 2] No such file or directory: '<src>'`, and a parse
bundle is written with the module's 0400 default too (the constructor
rewrites an unset `mode` for BOTH actions).

**Fixture.** The round's playbook is deterministically regenerated from a
random seed and its round directory was pruned, so the tasks below are
the generator's own argument shapes for the recorded mutation set
(`Jinja` on the private key path, a garbled `privatekey_content`
injection, `other_certificates` sampled from the work tree's
directory/plain-text fixtures), each registering and dumping its result
the way the corpus's other kpg cases do. `flags.txt` is `--check --diff`,
the mode the kpg runner uses. `key.pem`/`cert.pem` are ordinary
self-signed inputs; nothing in the transcript depends on their bytes
(check mode never parses them). `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.

**Coverage.** `test/integration/openssl_pkcs12_test.cr` pins the plugin's
own wire results (check-mode shape, `privatekey_path` only when the task
passed it, an unchanged export carrying `mode`, the 0400 parse bundle);
the `--check --diff` transcript here is the byte-for-byte gate.

**Environment note.** The garbage-`privatekey_content` message a REAL
run produces depends on the cryptography release: this box has 43 (whose
`load_pem_private_key` reports `Could not deserialize key data`), the
kpg reference images have 50+ (`Unable to load PEM file ...
MalformedFraming`, which is what `Pkey.load_checked` models and what the
rounds compare against - see issue #1634). No expected.out line here
depends on that choice.
