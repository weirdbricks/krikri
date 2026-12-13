# #2639 - openssh_keypair: the result dict and the changed/ok/failed verdicts

- Issue: https://github.com/weirdbricks/krikri/issues/2639
- Module: `community.crypto.openssh_keypair` (kpg schema-fuzz rows
  `000008-multi-openssh_keypair-chaos.yml`, run `kpg___1794776999`
  and its `-check` sibling, signature `9a399c03e1c5`)
- Class: output gap (result keys, `comment` in the generated key,
  wrong verdicts, missing failure keys/wording)

**What the round found, and what was already fixed.** Both divergent rows
carry signature `9a399c03e1c5`, which keys #1307: in that playbook the
openssh_keypair task fails on `type: ecdsa, size: 2` before touching any
key, and the only difference was the size message's "will cause this
module to fail" vs "will cause the module to fail". #1307 was fixed the
same day (`6190ba006`), and the round's playbook now replays byte-identical
on current `main`. The 5-week divergence share is that one fixed wording,
not a live gap.

**What the review found, still present on `main`.** A live differential
against ansible-core 2.21.6 + community.crypto 3.1.1 (this box's copy is
3.1.1, krikri's pin) over an existing keypair - the shapes the generator
builds around one - found the module's *result dict* and several verdicts
wrong, because `plugins/openssh_keypair.cr` had re-derived the module's
behaviour instead of following community.crypto's `KeypairBackend`:

1. every success result carried an extra `msg` (`"SSH keypair
   generated/updated at ..."`). Real exits through `exit_json(**result)`,
   so a registered result has exactly `size`, `type`, `filename`,
   `fingerprint`, `public_key`, `comment`, `changed`, `failed`.
2. `state: absent` returned only `changed` (+ that `msg`). Real loads both
   files *before* the absent branch, so the result still reports the
   removed key's `size`, `type`, `filename`, `fingerprint`, `public_key`
   and `comment`.
3. the check-mode preview of a key that does not exist yet returned
   krikri's own "Would generate SSH keypair at ... (check mode)" and
   omitted `fingerprint`/`public_key`/`comment`; real emits the same
   six-key dict with empty strings. A playbook that dumps the registered
   result failed outright against krikri
   (`object of type 'dict' has no attribute 'public_key'`).
4. a generated key without `comment:` got ssh-keygen's `user@host`
   default comment; real's `KeygenCommand.generate_keypair` always passes
   `-C ''`, so the key's comment is `""` (and its .pub line has no third
   field).
5. a different key TYPE at the same bit size was treated as valid: real's
   `_private_key_valid` compares size AND type, so an existing 256-bit
   ed25519 key with `type: ecdsa, size: 256` is regenerated (changed);
   krikri reported ok and kept the ed25519 key.
6. `regenerate: fail` with a mismatched key reported ok; real fails the
   task with `Key has wrong type and/or size. Will not proceed. ...`.
7. a missing or corrupt `.pub` was left alone (ok); real's
   `_restore_public_key` rewrites it from `ssh-keygen -y` (changed) and
   then applies `comment:` through `ssh-keygen -c` - including real's own
   quirk that `-c` is a no-op when the private key already carries the
   requested comment, which leaves a restored .pub commentless.
8. a path whose base directory does not exist failed with a quoted
   directory and no `name` key; real's `_check_if_base_dir` says `The
   directory <dir> does not exist or the file is not a directory` and
   carries `name: <dir>`.
9. `path` did not expand `$VAR` (Ansible's `path` type is
   `expanduser(expandvars(...))`).
10. check mode actually chmod'd/chown'd the pair (`mode: 0604` in check
    mode left the private key 0604, which then made the *next* task fail
    with "Unable to read the key" because ssh-keygen refuses a
    group-readable private key) where real's setters only report
    `changed`.

All ten are fixed in `plugins/openssh_keypair.cr`, which now follows the
backend's own steps (load both files, `_validate_key_load`,
`_should_generate`/`_public_key_valid`, reload, `_update_permissions` on
both paths). The `ssh-keygen` argv, the per-task `ansible-tmp-<...>`
staging path and `run_command`'s failure shape (`msg` = stderr without its
newline, plus `cmd`/`rc`/`stdout`/`stderr`/`*_lines`) are covered by
`test/unit/openssh_keypair_backend_test.cr` instead of this transcript,
because the message a real `ssh-keygen` prints for `type: dsa`/`rsa1`
depends on the host's OpenSSH build.

**Fixture.** `fixture-ed25519{,.pub}` is one committed keypair, copied into
`work/` by the playbook, so every fingerprint and public key in
`expected.out` is deterministic (nothing here generates into a fresh
path, which would also make real's `preserved_copy` chattr the new file -
unsupported on a tmpfs scratch, and not something krikri models).
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.crypto 3.1.1.
