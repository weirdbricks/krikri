# #3815 - comment filter prefix_count/postfix_count mishandle string and invalid values

- Issue: https://github.com/weirdbricks/krikri/issues/3815
- Module: `ansible.builtin.debug` (templating `ansible.builtin.comment`)
- Class: behaviour (non-int count operands silently fell back to 1)

## What diverged

Real's `comment` composes its prefix with
`str("%s%s" % (p['prefix'], p['newline'])) * int(p['prefix_count'])` and
its postfix with `range(p['postfix_count'])`, inside the same `if
p['prefix']:` guard for the prefix side. krikri read both counts with
`kwargs[...]?.try(&.as_i?) || 1`, so:

```
 real 2.21.6:                          krikri-before:
 {{ 'a' | comment(prefix_count='2') }}
   -> "#\n#\n# a\n#"  (int('2') == 2)     -> "#\n# a\n#"  (fell back to 1)
 {{ 'a' | comment(prefix_count='abc') }}
   -> fatal: invalid literal for        -> "#\n# a\n#"  (fell back to 1)
      int() with base 10: 'abc'
```

The fix parses prefix_count like CPython `int()` (numeric strings with
Python's whitespace/sign/Unicode-digit/underscore grammar convert,
invalid values raise int()'s wording, floats truncate, None/containers
fail with int()'s TypeError) and postfix_count through `range()`'s index
check (only bool/int pass - even a numeric string raises `'str' object
cannot be interpreted as an integer`, which is where the issue's
prescribed int() parsing would have diverged from real in the opposite
direction). Real's evaluation order is preserved: int(prefix_count)
before the operand's `str.replace` check, range(postfix_count) after it,
and a falsy prefix skips the prefix count's conversion entirely. Wide
ints (bigger than Int64) travel as BIGINT sentinels and fail with
CPython 3.13's own `cannot fit 'int' into an index-sized integer`
overflow wording, live-verified against ansible-core 2.21.6.

## Fixture

The issue's two minimal playbooks, verbatim (numeric-string prefix_count
succeeds, invalid-string prefix_count fails during argument templating,
before the debug module runs). The first play's module run pulls in
ansible's ssh import chain on this box, whose CryptographyDeprecation-
Warning is capture-machine noise; env.txt suppresses it (krikri has no
such import). `expected.out` was captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`; krikri output is never used as the
recording.