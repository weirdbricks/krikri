# 3643 - is uri rejects falsy non-string operands real accepts

- Issue: https://github.com/weirdbricks/krikri/issues/3643
- Class: test plugin operand coercion

## What diverged

ansible-core's `uri` test calls `urlparse(value)`, whose `_decode_args`
coerces any falsy non-string operand (`0`, `0.0`, `false`, `[]`, `{}`) to an
empty string, so `is uri` is true for all of them. krikri's `uri_test`
returned false for every non-string except null.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
