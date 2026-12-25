# 3460 - range() on a float literal

- Issue: https://github.com/weirdbricks/krikri/issues/3460
- Class: output text - template error wording differs from real ansible

## What real does (ansible-core 2.21.6)

`range(1.5)` fails the task with `'float' object cannot be interpreted as an integer`, naming the argument's own Python type.

## What krikri did

The fallback evaluator's `.as_i` cast leaked a Crystal TypeCastError naming the cast site, and an earlier narrowing always said `'str'` regardless of the argument.

## Fixture

`expected.out` (and `exit_code.txt`, real's rc 2) are `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore). The failure happens during task-args finalization, before any module runs, so the case needs no daemon or host mutation.
