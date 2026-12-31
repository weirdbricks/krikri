# 3805 - lists_mergeby silently ignores unknown keyword arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3805
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (a task that must fail succeeds)

**What diverged.** krikri accepted any keyword argument to
`community.general.lists_mergeby`: the krikri-jinja registration read only
`recursive`/`list_merge` and dropped the rest, and the hand-rolled
FilterEngine's kwarg pre-parse folded an unknown `name=` argument into the
positional list (corrupting the merge key with it). Real community.general
14.1.0's `lists_mergeby(*terms, **kwargs)` accepts any keyword at Python
binding and refuses the unknown ones itself with
`AnsibleFilterError("'recursive' and 'list_merge' are the only valid keyword
arguments.")` - note the trailing period, unlike the period-less wording of
ansible.builtin.combine's same check (ansible-core 2.21.6
`plugins/filter/core.py`). The plugin's keyword check runs before its
`len(terms) < 2` terms check, so the keyword error wins over the
missing-merge-key error. The plugin name in the wrapper is the FQCN
`community.general.lists_mergeby` (real ansible resolves the bare spelling
to "No filter named 'lists_mergeby'." and never reaches the plugin).

The case ships the pinned 14.1.0 release's `lists_mergeby.py` verbatim under
`envcoll/` (the filter imports nothing from its own collection) and points
`ANSIBLE_COLLECTIONS_PATH` at it, as #3798's case does for ansible.utils.

`expected.out` is real ansible-core 2.21.6.