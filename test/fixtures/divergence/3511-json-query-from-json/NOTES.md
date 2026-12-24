# 3511 - json_query sorts and by-functions on from_json data

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: regression guard (real succeeds; krikri must keep succeeding)

## What must hold

Real ansible-core 2.21.6 with community.general 12.5.0 runs each query in
the playbook to completion: sort() and max() of a from_json list, sort(),
sort_by(), max_by() and min_by() on a from_json list of dicts, and sort_by()
on a filtered list. The data is untagged there, and the plugin never fails a
query on a tag. An earlier version of the #3511 change failed these, which
broke valid playbooks; this case keeps them passing.

## Coverage

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The vars-data sort and by-function errors that
real ansible raises are not in this case, because krikri does not fail on a
tag (see `3511-json-query-errors` for the wording it does match).
