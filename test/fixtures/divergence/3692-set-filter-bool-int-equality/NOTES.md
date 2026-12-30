# 3692 - set filter fallback loses Python bool/int equality

- Issue: https://github.com/weirdbricks/krikri/issues/3692
- Class: Jinja set filters (union/intersect/difference/symmetric_difference)

## What diverged

Python sets compare `True == 1` and `1 == 1.0`. krikri's set-filter
fallback (used whenever an operand is not all-Int64 or all-String) deduped
by canonical JSON text, so `[true] | union([1])` kept both `true` and `1`
instead of collapsing to `[true]`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
