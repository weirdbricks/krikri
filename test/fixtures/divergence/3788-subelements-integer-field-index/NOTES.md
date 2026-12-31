# #3788 - subelements filter rejects integer field items on list values

- Issue: https://github.com/weirdbricks/krikri/issues/3788
- Class: tier 1 (filter result) + tier 2 (Python IndexError wording)

## What diverged (live-verified against ansible-core 2.21.6)

`ansible.builtin.subelements` applies Python's `values[subelement]` to every
field item. An integer item listed alongside a key (`subelements(['a', 1])`)
indexes the list value it selects, but krikri stringified list field items and
treated every non-dict intermediate as a dictionary lookup, failing with
`the key 1 should point to a dictionary, got '[[5, 6], [7, 8]]': list indices
must be integers or slices, not str`.

## Fix

The filter keeps list field items as their original JSON values, keys mappings
with string fields, indexes lists (and strings) with integer fields using
Python's negative-index and out-of-range rules, and reports the matching
TypeError/IndexError text for other shapes.

## Case

The issue's `debug` task indexing the second list element with `['a', 1]`;
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
