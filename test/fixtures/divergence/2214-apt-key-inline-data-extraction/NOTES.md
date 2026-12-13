# #2214 - apt_key: a failed key-material parse names a temp file, not 'inline data'

- Issue: https://github.com/weirdbricks/krikri/issues/2214
- Role: `darkwizard242.adoptopenjdk` (ubuntu, round round29936768), task
  "Debian/Ubuntu Family | Add gpg signing key for adoptopenjdk-11-hotspot"
- Class: output gap - the failure message and its result keys differ.

**What diverged.** The role's apt_key task has no `id:`, so the module
derives one from the key material it fetched from
`https://adoptopenjdk.jfrog.io/adoptopenjdk/api/gpg/key/public`. That URL now
302-redirects to an HTML landing page, so the fetched bytes are not a PGP key
and the derivation fails. Real ansible failed with

```
[ERROR]: Task failed: Module failed: Unable to extract key from 'inline data'
fatal: [...]: FAILED! => {"changed": false, "msg": "Unable to extract key from 'inline data'", "stderr": "gpg: directory '/root/.gnupg' created\ngpg: keybox '/root/.gnupg/pubring.kbx' created\ngpg: WARNING: no command supplied. ...\ngpg: no valid OpenPGP data found.\ngpg: processing message failed: Unknown system error\n", "stderr_lines": [...], "stdout": "", "stdout_lines": []}
```

while krikri failed with

```
[ERROR]: Task failed: Module failed: Unable to extract key from /tmp/.krikri-playbook-apt-key-b14emhp2
fatal: [...]: FAILED! => {"changed": false, "msg": "Unable to extract key from /tmp/.krikri-playbook-apt-key-b14emhp2"}
```

**Why krikri had it wrong.** ansible's `get_key_id_from_data` is
`get_key_id_from_file(module, '-', data)`: it hands gpg the bytes on stdin,
so its failure can only say `'inline data'`, and its `fail_json` carries the
parse's own `stdout`/`stderr`. krikri staged the material into a temp file,
passed that path to gpg, dropped stderr with `2>/dev/null`, and reported the
temp path in the message - a random value where ansible has a constant, plus
the loss of the only diagnostic (`gpg: no valid OpenPGP data found`). The
parse also ran under a throwaway `--homedir`, which reworded gpg's own
`~/.gnupg` creation lines with that throwaway path.

**Fix.** `plugins/apt_key.cr` now runs the parse exactly as ansible does:
`gpg --with-colons <file>` for `file:` material, `gpg --with-colons -` with
the staged bytes on stdin for `url:`/`data:`, under `lang_env`'s four locale
vars, with no `--homedir` override and no stderr suppression; the failure
result is `msg` (`Unable to extract key from '<source>'`, the source being
`inline data` or the `file:` path) plus
`stdout`/`stderr`/`stdout_lines`/`stderr_lines`.

**Fixture.** The role's task is copied verbatim, with the key material handed
to the module as `data:` instead of `url:`: the corpus has no network, and
ansible runs both through the same `get_key_id_from_data` path (its
`download_key` turns a fetched url into that same byte string). The bytes are
the redirect target's HTML. `bin/apt-key` is a no-op double for
`find_needed_binaries()` on this apt-key-less box; nothing ever executes it,
because the parse fails first. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 - its `HOME` is the
case's scratch dir, so gpg's own `~/.gnupg` creation lines are part of the
recording and pin the no-`--homedir` half of the fix.
