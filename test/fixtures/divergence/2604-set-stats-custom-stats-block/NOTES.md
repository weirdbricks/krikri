# #2604 - set_stats' custom stats block and its aggregation rules

- Issue: https://github.com/weirdbricks/krikri/issues/2604
- Playbook: hand-written (the kpg rounds that flagged set_stats compare the
  task lines, and at HEAD those already match; the module's only visible
  effect is the end-of-run block below, which no round enables)
- Class: ansible.builtin.set_stats action plugin: AggregateStats.custom
  aggregation semantics and the default callback's `CUSTOM STATS:` block

`set_stats` runs entirely as a controller-side action plugin. Its result
carries `ansible_stats`, which the strategy folds into
`AggregateStats.custom`; the default stdout callback prints that after PLAY
RECAP when `show_custom_stats` is on (`env.txt` sets
`ANSIBLE_SHOW_CUSTOM_STATS=1`; ansible.cfg's `[defaults] show_custom_stats`
is the other switch). Four things differed at HEAD, all visible here:

- Banner and colour: real runs the message through `Display.banner`, so
  `CUSTOM STATS:` is padded with `*` to the display width, is never
  colourised, and gets a blank line on either side; krikri printed a cyan
  bold bare label.
- Bucket order and labels: real sorts the per-host buckets, skips `_run` in
  that loop and prints it last under `RUN: `; krikri printed the run bucket
  first, unlabelled, then the per-host buckets in insertion order.
- The dump: real prints each bucket through `_dump_results(...)` -
  `json.dumps(indent=1, sort_keys=True, ensure_ascii=False)` with the
  newlines stripped - so keys are sorted, nesting keeps Python's indent
  spacing and non-ASCII goes through raw; krikri printed compact JSON in
  insertion order with `\u` escapes.
- Order against the profile_tasks callback: the block belongs to the
  default callback's `v2_playbook_on_stats`, which runs before the
  aggregate `TASKS RECAP` callback; krikri emitted it after.

The aggregation itself was wrong too, which is what decides the values in
the block. `AggregateStats.update_custom_stats` only combines a new value
whose type satisfies `isinstance(what, type(stored))`; it does so with `+=`
(ints add, strings and lists concatenate, bools sum to an int) and silently
DROPS a mismatched value, keeping the first. Mappings go through
`merge_hash` (recursive, newer mapping wins at the leaves, lists replaced,
not appended). krikri summed numbers only and overwrote everything else, so
`counter`, `word`, `items`, `mapping` and `mismatched` all disagreed.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
