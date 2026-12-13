# #2550 - deb822_repository review (7.4% divergent share)

- Issue: https://github.com/weirdbricks/krikri/issues/2550
- Class: output text - the rendered `.sources` content and the result dict

**What diverged.** A differential review of krikri's deb822_repository
against ansible-core 2.21.6 (live repros in mount namespaces over
scratch /etc/apt trees) found:

- `key_filename` came back null for a local `signed_by` path; real
  reports the path itself (write_signed_by_key returns it as the
  keyring it "wrote").
- result dicts carried no `dest` stat block (gid/group/mode/owner/
  size/state/uid from `exit_json`'s add_path_info).
- a key fingerprint was comma-normalized; the module passes anything
  that is neither a file nor a URL through verbatim.
- an empty (or newline-led) field value rendered with a trailing space
  instead of Deb822.dump's bare "Field:".
- `date_max_future` kept its wire text; it is `type: int`, so
  `"007"` renders as `Date-Max-Future: 7`.
- a failed `signed_by` URL download surfaced as krikri's own
  "Plugin execution failed: ..." instead of real's uncaught
  "Task failed: Module failed: Could not fetch signed_by key: ..."
  chain - and check mode skipped the download entirely, where real
  fetches and fails (and picks .asc/.gpg from the payload).
- `mode:` was only applied when the content changed. The module calls
  set_mode_if_different on every exit, so a file whose bytes already
  match but whose mode drifted is still changed (and chmodded); an
  invalid mode fails with "mode must be in octal or symbolic form"
  AFTER the file is written.

**What the playbook pins.** The pure-rendering half, all in check mode
(no /etc/apt write, so it replays in-process on any machine): the full
field set, a local key file (key_filename + the path in Signed-By), a
fingerprint list kept verbatim, and an empty Signed-By line.

**Not pinned here.** State mutation under /etc/apt (mode drift on an
existing file, the invalid-mode failure's stat block, absent's removal
of the keyring) needs root; it is covered by the scratch-tree specs in
test/integration/deb822_repository_test.cr through the
`_sources_list_d`/`_keyrings_dir` overrides.
