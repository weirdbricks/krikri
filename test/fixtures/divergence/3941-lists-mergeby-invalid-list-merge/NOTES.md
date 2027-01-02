# 3941 - lists_mergeby accepted an invalid list_merge value that real rejects

- Issue: https://github.com/weirdbricks/krikri/issues/3941
- Role: none (found by the audit sweep of `src/krikri/variable_substitutor/filter_core.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (a task that must fail succeeds)

**What diverged.** `FilterCore.lists_mergeby` never validated `list_merge`,
falling into `merge_into`'s default replace branch for an unknown mode. Real
community.general 12.5.0 calls `ansible.utils.vars.merge_hash` for every keyed
item, which rejects the spelling first with
`merge_hash: 'list_merge' argument can only be equal to 'replace', 'keep',
'append', 'prepend', 'append_rp' or 'prepend_rp'`. krikri merged and succeeded.

The case ships the pinned 12.5.0 release's `lists_mergeby.py` verbatim under
`envcoll/` and points `ANSIBLE_COLLECTIONS_PATH` at it.

`expected.out` is real ansible-core 2.21.6.
