# #2532 - apt_key: validation and failure shapes the plugin worded differently

- Issue: https://github.com/weirdbricks/krikri/issues/2532
- Role: none single - a coverage review of `ansible.builtin.apt_key`
  (21.7% divergent share over the last 5 weeks) against ansible-core
  2.21.6.
- Class: output gap (failure wording/shape), plus one behavioural gap
  (a bogus `state:` fell through to the add path).

**What diverged.** Comparing `plugins/apt_key.cr` against the installed
ansible-core 2.21.6 `apt_key.py` (and verifying each shape live with
`ansible-playbook` against a stub `apt-key`, so the host keyring was
never touched) found the failure paths krikri worded from its own
imagination instead of the module's `fail_json` calls:

- No `id:` and no material: ansible derives nothing, sets `r['id'] =
  None`, and fails `Invalid key_id` carrying `id: null`. Krikri failed
  `Missing required parameter: url or data` (present) / `...: id`
  (absent) - strings that exist nowhere in `apt_key.py`.
- Explicit `id:`, key not listed, no material: ansible walks every
  source branch empty and fails `No key to add ... how did i get
  here?!?!` with `changed: true` and the whole `r` dict. Krikri again
  answered with the invented missing-parameter text.
- `apt-key add` exits non-zero: ansible fails `Unable to add a key from
  binary data` (data:/url: bodies on stdin) or `Unable to add a key
  from file <path>` (with a `keyfile` key), carrying the composed `cmd`
  (resolved binary path), `rc`, `stdout`/`stderr` and the `*_lines`
  splits. Krikri answered `apt-key add failed: <stderr>`.
- `apt-key del` exits non-zero: `Unable to remove a key with id
  <short_id>` plus the same run_command context. Krikri answered
  `apt-key del failed: <stderr>`.
- A del that succeeds without removing the key failed msg-only in
  krikri; ansible's `fail_json(msg=error_no_error % 'the key was not
  removed', **r)` carries `changed`, `id`, `short_id`, `fp`, `key_id`,
  `before` and `after`.
- `all_keys` failures were msg-only in krikri and a missing `keyring:`
  file short-circuited to a synthetic empty listing. Ansible fails
  `Unable to list public keys` with `cmd` (resolved binary, raw
  keyring), `rc`, `stdout`/`stderr`. A `keyring: ~/...` also reaches
  apt-key tilde-expanded (path-type parameter handling) - krikri
  checked and passed the literal `~` path.
- `file:` was staged through `cp` before parsing/adding, so a missing
  file failed `Failed to read key file ... cp: cannot stat ...`.
  Ansible hands the path itself to `gpg --with-colons` (derivation) or
  `apt-key add` (add), and the child's own error is the failure.
- Downloads quoted the raw `url:` - credentials leaked into the log.
  Ansible interpolates `mask_url(url)` (`****:****@`). Schemeless urls
  fail standalone (`unknown url type: '<url>'`, `status: -1`,
  `url: <masked>`), unsupported schemes are a URLError under the
  prefix, a space in the path is http.client's control-character
  guard, and a reset peer is fetch_url's OSError branch
  (`Connection failure: [Errno 104] ...`) - krikri leaked curl's own
  exit-1/3/56 stderr under an invented `Failed to fetch key from`
  prefix.
- `parse_key_id` validated with a strict hex regex. Ansible validates
  with `int(key_id, 16)`, which accepts a leading sign, surrounding
  whitespace, and single underscores between digits - and slices the
  result verbatim, so `+DEADBEEFCAFEF00`, `DEAD_BEEF_CAFE_F00D` and
  ` DEADBEEFCAFEF00D ` all parse (and match nothing in the listing).
- A `state:` outside `absent|present` was never validated in the
  plugin: the engine's downcased dispatch sent anything non-`absent`
  down the add path. AnsibleModule's choices validation fails first,
  ahead of `find_needed_binaries`.

**Fix.** `plugins/apt_key.cr` now mirrors `apt_key.py`'s control flow
and `fail_json` shapes site by site: the derivation block (keyserver
check, url download, file/data derivation) runs before the state
branches exactly as the module's does, the add branches are
filename/data/keyserver/url in the module's order, every apt-key
invocation runs under the `get_bin_path`-resolved binary, and each
failure carries the keys the module's fail_json carries, in order.

**Fixture.** Hand-written (there is no single role task - the review
pinned the module's own failure shapes), run against a no-op
`bin/apt-key` double so `find_needed_binaries` passes on this
apt-key-less box; every task fails before any add, so the host keyring
is never touched. The credentialed-url task points at loopback port 1
(refused instantly on both engines - no network). `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
The add/del/list failure shapes that need a stateful apt-key double
are pinned by plain regression specs in
`test/integration/apt_key_test.cr` instead (a corpus transcript cannot
carry the stub's resolved path).
