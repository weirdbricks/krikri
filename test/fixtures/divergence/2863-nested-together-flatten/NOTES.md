# #2863 - nested/together lookups do not flatten each product row

- Issue: https://github.com/weirdbricks/krikri/issues/2863
- Class: wrong result shape from a lookup.

## What diverged

nested.py and together.py run every product/zip row through
`LookupBase._flatten`, which EXTENDS a list/tuple member into the row and
appends everything else - one level only. krikri returned the rows with the
list arguments nested: `[[[1, 2], "a"], [[3], "a"]]` for
`nested([[1,2],[3]], ['a'])` where real answers `[[1, 2, "a"], [3, "a"]]`,
and `[[["a", "b"]], [[1]]]` for `together([['a','b'],[1]])` where real
answers `[["a", "b"], [1]]`.

## What this fix reproduces

Both lookup arms splice a list/tuple row member into the row (one level, not
the recursive flatten the `flattened` lookup uses), matching
`LookupBase._flatten`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
