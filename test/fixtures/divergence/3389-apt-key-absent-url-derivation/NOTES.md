# #3389 - apt_key state: absent with url: and no id: never derived the key id

- Issue: https://github.com/weirdbricks/krikri/issues/3389 (code-quality
  audit of `plugins/apt_key.cr`; the behavioural finding is fixed here)
- Role: none single - found reading the plugin against the real module's
  control flow (the same derivation-block shape mircomasa.filebeat's
  temporary elasticsearch-key task exercises for `data:`).
- Class: behavioural gap on the `state: absent` path.

**What diverged.** `add_key` marks a fetched url: body with
`STAGED_URL_DATA` and derives the key id from it, but `remove_key` never
did: it staged the download into the tempfile and then only derived when
`file_path || data` was set - and `data` stayed nil for a url:-only task,
so the id stayed unresolved and the task failed `Invalid key_id` with
`id: null`. Real apt_key.py's derivation block runs in `main()` BEFORE
the state branches (`if not key_id: ... if url: data = download_key(...);
if filename: get_key_id_from_file elif data: get_key_id_from_data`), so
`apt_key: {url: ..., state: absent}` without any id: resolves the id from
the material the url points at and removes - or reports absent - that
key. The plugin's own comment claimed exactly that behaviour while the
code did not implement it.

**Fix.** `remove_key` now mirrors `add_key`: after the derivation block's
download it sets `data = STAGED_URL_DATA` and stages/derives with
`already_downloaded:`, so the fetched bytes feed `gpg --with-colons -`
once and the id resolves the same way it does for state: present.

**Fixture.** Hand-written (there is no single role task). The url is
served by the case's own loopback stand-in (`serve_key.py`, the 2151
pattern) because the fix only shows after a successful download; the key
is the corpus-real `apt_key_spec_valid_key.asc` so gpg's derivation
succeeds. A stub `bin/apt-key` (playbook_dir/bin, first on PATH) lists an
empty keyring, so the derived id is absent and the task ends
ok/changed=false on both engines. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
