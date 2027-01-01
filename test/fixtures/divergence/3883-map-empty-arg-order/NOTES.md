# 3883 - map's missing filter argument is refused before iterating

- Issue: https://github.com/weirdbricks/krikri/issues/3883
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (#3883); no role
- Class: tier-1 behaviour (task verdicts)

Jinja's `sync_do_map` calls `prepare_map` before iterating, and
`prepare_map`'s non-attribute branch indexes `args[0]`, raising
`FilterArgumentError: map requires a filter argument` when no filter was
given. Real ansible-core 2.21.6 fails `{{ 1 | map() | list }}` with

    The filter plugin 'ansible.builtin.map' failed: map requires a filter
    argument

krikri's engine-side `map` registration ran its non-iterable guard first
and reported `'int' object is not iterable`, preempting the missing-filter
error (the same for `{{ 5 | map(default='x') }}`).

The check sits after Jinja's `if value:` gate: a falsy operand never reaches
`prepare_map` and simply yields nothing.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6; the tool's `exit_code.txt` pins real's rc=2 for the
failed task, which the replay asserts alongside the transcript.
