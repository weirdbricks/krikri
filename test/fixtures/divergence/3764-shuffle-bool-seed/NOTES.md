# 3764 - shuffle stringifies true seed instead of seeding with integer 1

- Issue: https://github.com/weirdbricks/krikri/issues/3764
- Class: Jinja shuffle filter seed typing

## What diverged

Python's `bool` subclasses `int`, so ansible's `shuffle(true)` constructs
`random.Random(True)`, which is `Random(1)`. krikri only recognized
`Int64` seeds and fell back to string seeding with `"True"`, hashing it
through CPython's string-seed path and returning a different permutation.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
