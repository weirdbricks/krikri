# 3460 - range() on a variable holding a float

- Issue: https://github.com/weirdbricks/krikri/issues/3460
- Class: output text - template error wording differs from real ansible

## What real does (ansible-core 2.21.6)

A float read from a variable is an `_AnsibleTaggedFloat` in real, so `range(badfloat)` fails with `'_AnsibleTaggedFloat' object cannot be interpreted as an integer`.

## What krikri did

The narrowing always said `'str'`, so the tagged type never appeared.

## Fixture

`expected.out` (and `exit_code.txt`, real's rc 2) are `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore). The failure happens during task-args finalization, before any module runs, so the case needs no daemon or host mutation.
