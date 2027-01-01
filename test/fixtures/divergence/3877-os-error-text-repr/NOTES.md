# #3877 - os_error_text renders the OSError filename without CPython repr escaping

- Issue: https://github.com/weirdbricks/krikri/issues/3877
- Module: `ansible.builtin.file` (shared `FileAttrs.os_error_text`)

## What diverged

`FileAttrs.os_error_text` interpolated the raw path into `b'#{path}'`
instead of formatting it with CPython's bytes repr, so a path containing a
quote or backslash diverged from `str(OSError)`. Real ansible-core 2.21.6
renders the ENOENT on `/tmp/a'b\c` as `b"/tmp/a'b\\c"` (quote-switched to
double quotes, backslash escaped) where krikri emitted `b'/tmp/a'b\c'`.
`BasePlugin#python_bytes_repr` already had the correct repr; the two
renderers of the same OSError text now share one implementation.

## Fixture

`file: state=touch` on a path whose parent directory does not exist, with a
single quote and a backslash in the name: open() fails with ENOENT and
nothing is written. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
