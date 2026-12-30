# 3691 - set filters report membership wording for non-iterable operands

- Issue: https://github.com/weirdbricks/krikri/issues/3691
- Class: set filter TypeError wording

## What diverged

`difference`/`intersect`/`symmetric_difference` on a non-iterable left operand
fall back to a comprehension in real ansible, so they report `'int' object is
not iterable`, and `union` falls back to `unique(a + b)`, whose NotImplemented
result reports `'NotImplementedType' object is not iterable`. krikri reported
the membership-test wording `argument of type 'int' is not iterable` for all of
them.
