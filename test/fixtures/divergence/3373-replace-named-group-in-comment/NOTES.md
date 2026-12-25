# #3373 - a `(?P<name>` inside a `(?#...)` comment is not a defined group

- Issue: https://github.com/weirdbricks/krikri/issues/3373
- Module: `ansible.builtin.replace`
- Class: behaviour + output gap (krikri accepted the replacement, real crashes)

## What diverged

replace's replacement-template parser scanned the raw pattern text for
`(?P<name>)` instead of using PythonPattern.scan's parse, so a spelling
inside a `(?#...)` comment counted as a defined group. Real Python's
template parser then accepts `\g<x>` for a group the regexp never defined,
where real ansible crashes with `unknown group name 'x'` and leaves the
file untouched.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
