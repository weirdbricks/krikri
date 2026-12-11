# #2533 - assemble: fragment joining, delimiter decoding and validation shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2533
- Role: none single - a coverage review of `ansible.builtin.assemble`
  (20.3% divergent share over the last 5 weeks) against ansible-core
  2.21.6.
- Class: behavioural gap (assembled bytes) plus output gaps (failure
  wording/shape, check-mode attribute reporting).

**What diverged.** Comparing `plugins/assemble.cr` against the
installed ansible-core 2.21.6 `assemble.py` and its action plugin, and
verifying each shape live with `ansible-playbook`:

- Fragment joining: real inserts a linesep between fragments whenever
  the previous fragment did not end with one, with or without a
  delimiter. Krikri concatenated raw contents, so fragments lacking a
  trailing newline ran together (`onetwothree`) and an empty fragment
  vanished. The corpus case's first assemble pins the joined bytes
  through the registered-style dump.
- Delimiter: real runs `codecs.escape_decode` on the delimiter at
  every fragment boundary, so a literal `\n` in the delimiter becomes
  a newline, `\\` collapses once per boundary, and a trailing
  backslash (or bad `\x`) crashes the module at the second fragment.
  Krikri inserted the raw delimiter text.
- Invalid `regexp:`: real fails `Invalid Regexp (<re.error>) in
  "<pattern>"` (module path) or the bare re.error text (action path).
  Krikri dropped the uncompilable filter and assembled everything.
- `validate:`: a successful run now rides the result as real's
  `validation:` dict; the module rejects a validate without `%s`
  before reading fragments (an empty/null validate is skipped, as
  real's `if validate:`); a second `%s` fails Python's `%` formatting
  (`not enough arguments for format string`); on the
  `remote_src: false` branch validate goes through copy and fails
  `failed to validate` with exit_status/stdout/stderr keys.
- Attributes: `set_fs_attributes_if_different` runs at module-exit in
  check mode too, so mode-only drift reports changed and an
  unresolvable owner/group or a bad symbolic mode fails the task
  (with real's path/stat/details keys); a refused chown syscall now
  fails `chown failed` instead of being swallowed. A dest that is a
  directory fails the module's sha1 step (`attempted to take checksum
  of directory: ...`) before any write.

**Fix.** `plugins/assemble.cr` mirrors `assemble_from_fragments`
byte-for-byte (sorted fragments, add_newline, per-boundary
escape_decode with its mutation across boundaries), compiles the
regexp through the shared PythonPattern translator and fails invalid
patterns with Python's re.error wording, validates the `%`-format
before running, and reconciles owner/group/mode in check and normal
modes with basic.py's failure shapes. The executor's
`stage_assemble_dir` mirrors the action plugin's controller-side
crashes: an invalid regexp string and a bad escape_decode delimiter
fail before the plugin runs.

**Fixture.** Hand-written (there is no single role task - the review
pinned the module's own joining/validation shapes), with fragments
created by the play itself inside the scratch tree. `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core
2.21.6. The remaining shapes (empty fragments, octal escapes,
check-mode attributes, bad modes, remote_src-false validate) are
pinned by plain regression specs in `test/integration/assemble_test.cr`
and by direct engine comparisons during the review.
