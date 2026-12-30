# 3634 - int()-typed params reject Unicode decimal digits and Unicode whitespace

- Issue: https://github.com/weirdbricks/krikri/issues/3634
- Class: argument-spec int conversion / Python int(str) emulation

## What diverged

CPython `int(str)` accepts any Unicode decimal digit (category Nd) and strips
Unicode whitespace, so `int('١٢') == 12` and `int('\u00a01\u00a0') == 1`.
krikri's int conversion paths were ASCII-only, so a numeric module argument
written with non-ASCII digits failed the argument spec where real proceeds.

Here `wait_for: port: '١٢'` reaches real's module as port 12 and times out on
`127.0.0.1:12`; krikri rejected the argument spec with
`argument 'port' is of type str and we were unable to convert to int`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
