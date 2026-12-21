# #3134 - full byte-to-byte community.general.ini_file audit

- Issue: https://github.com/weirdbricks/krikri/issues/3134
- Class: tier-1/2 behaviour, result shape and error shapes from a full
  port comparison against community.general 12.5.0's `do_ini`.

**What diverged and was fixed in `plugins/ini_file.cr`:**
- `exclusive: false` state=present used to rewrite existing lines; real
  only claims matching values and appends the missing ones, and
  state=absent exclusive=false removes only active lines whose group-8
  value is in `values` (no values removes nothing).
- `allow_no_value: true` skips the exclusive override/cleanup passes and
  rewrites a following match to a bare line; krikri deleted lines there.
- `ignore_spaces` was ignored; real compares group-8 values and keeps
  existing spacing for active lines.
- `modify_inactive_option: false` was ignored; real uses
  `match_active_opt` for present passes.
- `section_has_values` was ignored; real selects the matching duplicate
  section, adds conditions on a new section and removes the matching one
  under state=absent.
- Section matching uses `^\[\s*<stripped section>\s*]` (inner spaces
  allowed, leading-space headers not, trailing text after `]` allowed),
  any line starting with `[` ends a section, and an empty section string
  is sectionless like Python's `if not section`.
- Text reading now mirrors `utf-8-sig` + universal newlines (BOM discarded,
  CRLF rewritten as LF), and a missing final newline sets changed.
- The write goes through an atomic temp+rename like real's `atomic_move`:
  symlinks are replaced when `follow: false`, preserved when `follow: true`
  (including dangling links via lexical realpath), new files get
  0666 & ~umask, and existing mode/owner are kept.
- `backup_file` is reported as `""` when backup was requested for a newly
  created file (real `backup_local` returns ''), and timestamps use
  `Time.local` like `time.localtime`.
- Missing-destination failure carries `rc: 257`; null `option` reproduces
  real's `re.escape(None)` module crash; permission/read errors and invalid
  UTF-8 reproduce Python's exception wording; `path` + `dest` emits the
  alias warning.
- `path`/`dest` alias resolution uses `_handle_aliases` order (alias wins).
- The playbook parser now preserves an ini_file `values:` scalar string
  (even JSON-looking) separately from the list wire, and JSON-encodes a
  string-element `section_has_values` list so argspec doesn't reject it.

**Fixture.** One scratch-only playbook pinning the above behaviours: the
content matrix, section/section_has_values edges, BOM/CRLF, backup shapes,
alias warning, create=false rc, null-option crash, invalid UTF-8 and
directory-path crashes. `env.txt`/`envcoll` pin community.general 12.5.0;
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
