# 3959 - lists_mergeby stringified a non-string merge key instead of rejecting it

- Issue: https://github.com/weirdbricks/krikri/issues/3959
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (a task that must fail succeeds)

**What diverged.** The `lists_mergeby` registration (and the hand-rolled
dispatch) stringified the merge key with `py_str`/`as_string`, so the integer
`5` became the key `"5"` and the task succeeded with an empty list. Real
community.general 12.5.0's `lists_mergeby` checks `isinstance(index, str)` and
raises `AnsibleFilterError("First argument after the lists for
community.general.lists_mergeby must be string. %s is %s")`; the task fails
with the `community.general.lists_mergeby` plugin wrapper.

The case ships the pinned 12.5.0 release's `lists_mergeby.py` verbatim under
`envcoll/` and points `ANSIBLE_COLLECTIONS_PATH` at it.

`expected.out` is real ansible-core 2.21.6.
