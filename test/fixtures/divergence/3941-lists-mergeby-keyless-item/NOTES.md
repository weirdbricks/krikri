# 3941 - lists_mergeby failed on an item missing the merge key that real skips

- Issue: https://github.com/weirdbricks/krikri/issues/3941
- Role: none (found by the audit sweep of `src/krikri/variable_substitutor/filter_core.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (a task that must succeed fails)

**What diverged.** `FilterCore.lists_mergeby` raised its own
`lists_mergeby: merge key 'name' not found in list item` error when an item
lacked the merge key. Real community.general 12.5.0's `list_mergeby` guards
the merge with `if index in elem.keys()`, so a keyless mapping is skipped and
the remaining items are returned (here `[{"name": "a"}]`). krikri failed the
task instead, and under the wrong plugin label (`ansible.builtin`).

The case ships the pinned 12.5.0 release's `lists_mergeby.py` verbatim under
`envcoll/` and points `ANSIBLE_COLLECTIONS_PATH` at it.

`expected.out` is real ansible-core 2.21.6.
