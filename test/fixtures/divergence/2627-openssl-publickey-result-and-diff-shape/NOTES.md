# #2627 - community.crypto.openssl_publickey: the module's dump() result, diff key and OpenSSH bytes

- Issue: https://github.com/weirdbricks/krikri/issues/2627
- Playbook: kpg `000026-multi-openssl_publickey-happy` (round
  `kpg___1795148473` and its `-check` sibling), task `Openssl_publickey #26.0`,
  reviewed against ansible-core 2.21.6 + community.crypto 3.1.1
- Class: output gap (result dict keys, `diff` payload, OpenSSH file bytes and
  idempotency verdict, state=absent shape, failure kwargs)

**What the round found, and what was already fixed.** Both divergent rows carry
signatures `b0b461e3a8ac` / `b2787f5523d5`, which key #1633 and #1634 - filed
from that same round and fixed the same night (`f43157400`, `d3e63f065`). The
kpg playbook replays byte-identical on current `main`, so the 4.6% share is
those two closed fixes, not a live gap. `000026`'s own task shape is pinned by
the `1633-`/`1634-` cases; this case pins what a *review* of the module found
still wrong beside them.

**What the review found (all present on `main` before this fix).** The plugin
had re-derived a "reasonable" success result instead of following
`PublicKey.dump()`, so every registered result diverged from real:

1. no `diff` key at all in a non-check-mode result. Real's `dump()` always
   carries `diff: {before, after}` built by `_get_info()`: `{}` for a missing
   side, `{"can_parse_key": false}` for content that is not a PEM public key (an
   OpenSSH line included - both sides go through `load_pem_public_key`), and
   `{can_parse_key, fingerprints{sha256}, type, public_data}` for a key it can
   parse. `--diff` therefore printed nothing where real prints the sorted-JSON
   dict diff (`--- before` / `+++ after` with the pretty `public_data`).
2. `state: absent` returned only `filename` (+ `backup_file`). Real dumps the
   whole dict: `privatekey` (null without `privatekey_path`), `filename`,
   `format`, `fingerprint: {}`, `diff: {"before": {}, "after": {}}`, and with
   `return_content` a `publickey` of null.
3. `privatekey` was omitted, not `null`, for the `privatekey_content` form.
   `publickey` was omitted, not `null`, whenever there was nothing to report.
4. `format: OpenSSH` wrote (and reported) the key with a trailing newline.
   cryptography's `Encoding.OpenSSH` serialization ends at the last base64
   character, so the file real writes is one byte shorter.
5. an existing OpenSSH line that carries a trailing comment was reported as
   changed. Real re-serializes the file's key through
   `load_ssh_public_key` first, so the comment (and any padding/whitespace)
   is gone before the comparison - the task is `ok:`.
6. the missing-base-directory failure lost `main()`'s own spelling: the
   directory is quoted in the message and the result carries it under `name`
   (`fail_json(name=base_dir, ...)`).
7. `path`/`privatekey_path` are Ansible `path` types - they get
   `os.path.expandvars` as well as `expanduser`, so a `$VAR/...` spelling was
   left literal.

**Fixture.** Key material is committed (`rsakey.pem` RSA-1024, `eckey.pem`
P-256, `ed25519key.pem` and its `ssh-keygen -y` line) so every modulus,
coordinate, fingerprint and diff payload in the transcript is deterministic;
`work/` is created by the playbook. The first task is the round's own
`Openssl_publickey #26.0` argument set, re-pointed at those keys.

`env.txt` pins the box's community.crypto 3.1.1 (the release krikri's
`collection_runtime_data.cr` pins) and the 2.21.6 python tree, because the case
runs with `HOME` pointed at its scratch directory - which otherwise hides both.

**Deliberately not pinned here.** The bad-passphrase and
unparsable-private-key messages are a `cryptography` version split. This box
carries 43.0.0, which still records the pre-50 `('Could not deserialize key
data...', [<OpenSSLError...>])` tuple; the plugin emulates the 51.0.1 text the
kpg reference image and the pinned reference hosts print ("Incorrect password,
could not decrypt key", "... MalformedFraming" - probed in
`localhost/kpg-img-real-debian`, and #1634's case already records the framing
half). `backup_file`'s `<path>.<pid>.<stamp>~` serial is a per-process number on
both engines (krikri's pid-shaped `PluginInvocation` serial), so no transcript
can pin it. A `path:` that is an existing directory fails with real's `Error
while writing result: Could not replace '<path>' with
b'/tmp/.ansible_tmpXXXXXX'.` - the random tempfile name is unreproducible by
construction.
