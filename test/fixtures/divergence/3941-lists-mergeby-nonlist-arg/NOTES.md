# 3941 - lists_mergeby silently ignored a non-list argument before the merge key

- Issue: https://github.com/weirdbricks/krikri/issues/3941
- Role: none (found by the audit sweep of `src/krikri/variable_substitutor/filter_core.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (a task that must fail succeeds)

**What diverged.** `FilterCore.lists_mergeby` skipped any pre-index term that
was not an array (`list.as_a? || next`) instead of rejecting it. Real
community.general 12.5.0's `lists_mergeby` checks `isinstance(sublist, Sequence)`
and raises `AnsibleFilterError("All arguments before the argument index for
community.general.lists_mergeby must be lists. %s is %s")`; the task fails with
the `community.general.lists_mergeby` plugin wrapper. krikri returned the
unmerged list and succeeded.

The case ships the pinned 12.5.0 release's `lists_mergeby.py` verbatim under
`envcoll/` and points `ANSIBLE_COLLECTIONS_PATH` at it.

`expected.out` is real ansible-core 2.21.6.
