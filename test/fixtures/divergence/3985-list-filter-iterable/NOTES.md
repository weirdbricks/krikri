# #3985 - hand-rolled list filter iterable semantics

- Issue: https://github.com/weirdbricks/krikri/issues/3985

**What diverged.** Jinja's `list` filter is Python's `list(value)`: a string
iterates per character (`'ab' | list` -> `['a', 'b']`) and a non-iterable such
as an int raises `'int' object is not iterable`. The hand-rolled FilterEngine
`list` branch only converted hashes (to their keys) and returned strings and
scalars unchanged, so a `when:` conditional over `5 | list` evaluated instead
of failing the task. `python_iterable_items` already carried the exact Python
semantics, and the branch now routes every operand through it.

**Fixture.** The issue's repro: `when: "((5) | list) == 5"` must fail the task
with the filter-plugin TypeError. `expected.out` is real ansible-core 2.21.6.
