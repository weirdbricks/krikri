# #3497 - handler loop resolution shares the regular-task loop funnel

- Issue: https://github.com/weirdbricks/krikri/issues/3497
- Class: code-quality refactor with parity fix (handler loop sources)

**What diverged.** The handler loop path duplicated the regular-task
loop-source resolution chain and had drifted from it: it omitted
`with_fileglob`, `with_file`, `with_dict`, and loop lookup sources, so a
handler looping over `with_fileglob:`/`with_file:` failed or ran with an
unbound `item` instead of iterating the resolved files. Both paths now call
the shared `resolve_task_loop_items`/`prepare_loop_items` funnel.

**Fixture.** Minimal handler using `with_fileglob:` and `with_file:`;
`expected.out` captured from pinned ansible-core 2.21.6.
