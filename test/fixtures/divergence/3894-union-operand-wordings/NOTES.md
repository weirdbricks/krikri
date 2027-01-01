# 3894 - union error wordings depend on both operands

- Issue: https://github.com/weirdbricks/krikri/issues/3894
- Class: set filter TypeError wording for union's `unique(a + b)` fallback

## What diverged

Real `union` falls back to `unique(a + b)`, so the TypeError comes from
Python's `+` over the two operand types: numeric + numeric yields a number
that `unique` cannot iterate (`'int' object is not iterable`); str + int is
`can only concatenate str (not "int") to str`; None + int is Python's
unsupported-operand wording; and int + a lazy list leaves NotImplemented
wrapped by the list's `__radd__` (`'NotImplementedType' object is not
iterable`, pinned by #3691). krikri hard-coded one union wording from the left
operand alone, so all three shapes reported the wrong message.
