# 3890 - shuffle treats unhashable list/dict seed as a deterministic string seed

- Issue: https://github.com/weirdbricks/krikri/issues/3890
- Class: Jinja shuffle filter seed typing

## What diverged

Python's `Random(list)`/`Random(dict)` raises `TypeError` (unhashable type),
which ansible's `randomize_list` swallows with `except Exception: pass`,
leaving `list(mylist)` in its original order. krikri seeded `PyRandom` with
`py_str(seed)` instead and shuffled deterministically.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
