# Issue #3823

- Issue: https://github.com/weirdbricks/krikri/issues/3823
- Diverged: `[[2],[1]] | sort(attribute='0')` failed the task here with
  "'missing' is undefined" where real ansible-core 2.21.6 sorts the lists by
  their element 0 and prints `[[1],[2]]`.
- Why: Jinja's `make_attrgetter` resolves every attribute segment through
  `_prepare_attribute_parts`, which turns an ALL-DIGIT segment into an integer
  and `Environment.getitem` indexes with it, so `attribute='0'` indexes each
  list (and each string) at 0. Krikri's `sort` filter resolved its attribute
  through `item_or_attr_path`/`item_or_attr`, which looked the segment up as a
  literal name only and never retried it as an integer index - so the lookup
  missed, fell through to the undefined marker, and the comparison failed.
  (`map`/`selectattr`/`sum` already integer-indexed via their own
  `map_attr_segment` resolver, which is why only `sort` diverged.)
- Fix: `item_or_attr` now retries a miss on an ALL-DIGIT segment as an integer
  index into lists and strings. Only all-digit segments are indexed: Jinja's
  `_prepare_attribute_parts` uses `x.isdigit()`, so a signed or non-digit
  segment stays a name (live-verified vs 2.21.6: real fails
  `sort(attribute='-1')` with "object of type 'list' has no attribute '-1'",
  so krikri must not negative-index either).

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.