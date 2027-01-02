# Issue #4009

- Issue: https://github.com/weirdbricks/krikri/issues/4009
- Diverged: `ansible.builtin.file` with `mode: "-755"` failed here with
  "mode must be in octal or symbolic form", where real ansible-core 2.21.6
  treats it as the octal value `int("-755", 8)` (-493) and chmods the file
  (the kernel masks the negative value to 07777).
- Why: basic.py tries Python's `int(mode, 8)` before the symbolic branch.
  Python's int() accepts an optional sign, so negative octal strings are
  numeric modes rather than symbolic ones; `FileAttrs.parse_mode` rejected
  any negative value other than zero.
- Fix: `FileAttrs.parse_mode` returns the negated octal value, which reaches
  chmod unchanged.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
