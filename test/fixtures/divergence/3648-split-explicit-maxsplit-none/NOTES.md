# 3648 - split treats explicit maxsplit=None as the default -1

- Issue: https://github.com/weirdbricks/krikri/issues/3648
- Class: tier 1 behaviour (wrong result / missing error)

**What diverged.** `'a|b' | split('|', none)` split on `|` and returned
`["a", "b"]` in krikri because an explicit `None` maxsplit was treated like
the omitted default `-1`. Python's `str.split('|', None)` calls `int(None)`
and raises `TypeError: 'NoneType' object cannot be interpreted as an integer`,
which ansible wraps as a filter-plugin failure.
