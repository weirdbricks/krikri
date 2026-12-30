# 3683 - filter_core: urlsplit lacks urllib.parse's C0/space strip and tab/newline removal

- Issue: https://github.com/weirdbricks/krikri/issues/3683
- Class: filter behaviour (wrong value)

## What diverged

CPython's `urllib.parse.urlsplit` lstrips leading C0 controls and spaces and
removes every tab, CR and LF before parsing. `FilterCore.urlsplit` parsed the
raw string, so `' http://x/y' | urlsplit('scheme')` and
`'ht\ttp://x' | urlsplit('scheme')` returned `""` instead of real ansible's
`"http"`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
