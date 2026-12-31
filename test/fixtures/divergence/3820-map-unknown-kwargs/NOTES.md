# 3820 - map silently ignores unknown keyword arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3820
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (split from #3661); no role
- Class: tier-1 behaviour (task verdicts)

Jinja's `prepare_map` pops `attribute=` and `default=` out of the map
filter's kwargs and refuses any remaining one with `FilterArgumentError:
Unexpected keyword argument '<name>'` - the first stray kwarg in
insertion order. Real ansible-core 2.21.6 fails the task with

    The filter plugin 'ansible.builtin.map' failed: Unexpected keyword
    argument 'bogus'

krikri's engine-side `map` registration took the attribute branch
whenever `attribute=` was present and silently ignored every other
kwarg, so `map(attribute='a', bogus=1)` answered the extracted values
and the task stayed ok.

The check sits where Jinja puts it, which pins two orderings:

- `sync_do_map` gates everything behind `if value:`, so a FALSY operand
  (`[]`, `none`, `''`, ...) never reaches `prepare_map` - no kwarg
  error, the result is just empty.
- `prepare_map` runs BEFORE iteration, so the kwarg refusal outranks a
  non-iterable operand's `'int' object is not iterable` TypeError.

The hand-rolled FilterEngine's map branch (the `when:`/conditional
route) ignored unknown kwargs the same way and is fixed in step; its
positional-filter-argument precedence (#3819's shape) is untouched.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the
failed task, which the replay asserts alongside the transcript.