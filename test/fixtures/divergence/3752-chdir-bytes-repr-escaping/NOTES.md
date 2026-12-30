# chdir bytes repr escaping

- issue: https://github.com/weirdbricks/krikri/issues/3752
- module: command (chdir failure)

## What diverged

`BasePlugin#python_bytes_repr` interpolated the raw path bytes into the
OSError filename shown by the `[ERROR]` block. CPython's `bytes.__repr__`
escapes backslashes, control bytes and non-ASCII bytes with `\xHH`, so a
chdir of `/tmp/a\b` renders as `b'/tmp/a\\b'` on real ansible-core 2.21.6.
krikri emitted `b'/tmp/a\b'` instead.
