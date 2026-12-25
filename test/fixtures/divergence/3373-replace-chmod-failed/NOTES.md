# #3373 - a refused replace chmod crashes the module like basic.py

- Issue: https://github.com/weirdbricks/krikri/issues/3373
- Module: `ansible.builtin.replace`
- Class: behaviour + output gap (krikri reported ok where real crashes)

## What diverged

basic.py's `set_mode_if_different` only swallows the symlink/broken-link
errnos; any other chmod OSError escapes as an uncaught module crash with
Python's `[Errno N] <strerror>: b'<path>'` text. krikri's replace
swallowed every chmod error with `File.chmod(...) rescue nil` and
reported an unchanged ok.

## Fixture

`/proc/version` refuses chmod for an unprivileged caller and the regexp
matches nothing, so the only thing that happens is the refused chmod.
The replay skips when the suite runs as root, like issue #2672's
chown/chgrp case.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
