# #2596 - an include-load failure inside block/rescue keeps failed= and books no rescued

- Issue: https://github.com/weirdbricks/krikri/issues/2596
- Class: dynamic include load failure inside a block with rescue:

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

The linear strategy books an include-load failure itself: it increments the
`failures` stat and calls `mark_host_failed`, bypassing the normal task-result
failure branch that moves a count into `rescued` when a block has a rescue
section. `rescue:` therefore RUNS, but the recap stays `failed=2 rescued=0`
for the two failing blocks here - even though both rescues complete. The
include statement's own result is registered before the loader raises, so a
rescue task reads `{changed: false, failed: false}` from its `register:`.

krikri moved the failure into `rescued` when the rescue was entered. The
included-file errors themselves are pinned by the sibling non-list cases; this
one pins the block accounting and the registered result for both a non-list
file and a missing file.
