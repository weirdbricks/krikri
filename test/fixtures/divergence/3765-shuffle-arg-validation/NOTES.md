# #3765 - `shuffle` accepts unknown kwargs and extra positional args

- Issue: https://github.com/weirdbricks/krikri/issues/3765

**What diverged.** `shuffle` read only `args[0]? || kwargs["seed"]?` and never
validated arity or keyword names. Real ansible-core 2.21.6 calls Python's
`randomize_list(mylist, seed=None)`, so `shuffle(foo=1)` fails with
`randomize_list() got an unexpected keyword argument 'foo'` and
`shuffle(1, 2)` fails with `randomize_list() takes from 1 to 2 positional
arguments but 3 were given`, while krikri silently shuffled in both cases.

**Fixture.** The issue's two-task repro; both tasks `ignore_errors: true` so
the recording pins both failure messages.
