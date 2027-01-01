# Issue #3872

- Issue: https://github.com/weirdbricks/krikri/issues/3872
- Diverged: `ansible.builtin.file` with `mode: "0o644"`, `"0000644"`,
  `"644 "` or a wide `"77777"` failed here with "mode must be in octal or
  symbolic form", where real ansible-core 2.21.6 applies the octal mode
  (the kernel masks `77777` to 07777).
- Why: basic.py tries Python's `int(mode, 8)` before the symbolic branch.
  Python's int() strips whitespace, accepts a `0o`/`0O` prefix and
  underscores, and accepts any number of octal digits; krikri's narrow
  `\A0?[0-7]{1,4}\z` regex rejected all of those spellings and fell
  through to symbolic validation, failing the task.
- Fix: `FileAttrs.parse_mode` now mirrors `int(mode, 8)` and the file,
  base-plugin and other file-attribute mode parsers delegate to it.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
