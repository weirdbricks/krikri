# #2767 - `batch(0)` drops the empty leading batch

- Issue: https://github.com/weirdbricks/krikri/issues/2767

**What diverged.** Jinja's `do_batch` compares `len(tmp)` with the linecount
before appending each item. For a zero linecount that matches on the first
item, so it emits an empty first batch and then the whole input
(`[[], [1, 2]]`); an empty input emits nothing (`[]`). krikri's
`Array#each_slice` grouping dropped the empty batch.

**Verified correction to the issue text.** The issue also expects a negative
size to yield the empty leading batch, but pinned real ansible-core 2.21.6 +
Jinja 3.1.6 never matches `len(tmp)` against a negative number:
`[1, 2] | batch(-1)` renders `[[1, 2]]`. This case pins the live behaviour
(captured from real) rather than the issue's expectation; `batch('x')`
likewise renders one batch, and `batch()` fails with `do_batch() missing 1
required positional argument: 'linecount'`.

**Fixture.** Both the task-argument and `.j2` `template:` shapes are pinned,
including the missing-argument failure.
