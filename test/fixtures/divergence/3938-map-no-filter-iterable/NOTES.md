# 3938 - map() with no filter argument on an iterable operand

- Issue: https://github.com/weirdbricks/krikri/issues/3938
- Source: audit sweep of src/krikri/filters/filter_dispatch.cr (#3938); no role
- Class: tier-1 behaviour (task verdicts)

Jinja's `sync_do_map` calls `prepare_map` before iterating. Its
non-attribute branch indexes `args[0]`, raising
`FilterArgumentError: map requires a filter argument` when no positional
filter was given - even for an iterable operand and even for a
kwargs-only call such as `map(default='x')` or `map(bogus=1)`.

krikri's hand-rolled `FilterEngine#dispatch_filter` returned the operand
unchanged when neither `attribute=` nor a positional argument was found,
so `[1] | map() | list` produced `[1]` with rc=0. The engine-side map
registration was already fixed for the direct task-arg path (#3883); this
case reaches the hand-rolled fallback through a stored variable whose
leading-parenthesis expression makes `ExpressionEvaluator` take its
hand-rolled filter-chain path.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6; the tool's `exit_code.txt` pins real's rc=2 for the
failed task, which the replay asserts alongside the transcript.
