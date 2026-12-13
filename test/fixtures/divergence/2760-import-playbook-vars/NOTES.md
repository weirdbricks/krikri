# #2760 - import_playbook applies the entry's vars, tags and when: (vars)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** real's `PlaybookInclude` folds the `import_playbook:`
entry's `vars:` into every imported play (`entry.vars | new_obj.vars`), so
the child sees them, the child's templated `hosts:` resolves against them,
and the import line's value wins over a same-named child play `vars:`
entry. krikri parsed the entry but applied none of it: the first play
printed `x=UNSET`, the second never matched a host
(`Could not match supplied host pattern`), and the third printed the
child's own value.

**Fixture.** Three imported plays - an entry var read by a child task, a
child `hosts: "{{ target_hosts }}"` supplied by the entry, and entry vs
child-play `vars:` precedence. `expected.out` is real ansible-core 2.21.6.
