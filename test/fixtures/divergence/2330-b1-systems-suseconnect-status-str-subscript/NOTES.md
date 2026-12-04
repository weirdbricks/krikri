# #2330 - b1-systems.suseconnect: a str subscript inside a filter argument

- Issue: https://github.com/weirdbricks/krikri/issues/2330
- Role: `b1-systems.suseconnect` (round 29940005, rocky, check phase)
- Class: `convert-registration-status-into-usable-data-structure|check|changed`

**What diverged.** `tasks/main.yml:31` registers `_suseconnect_status` from a
`command:` task, and `:36` folds it into a dict with
`set_fact:`/`with_items: "{{ _suseconnect_status['stdout'] | default([]) }}"`.
In CHECK mode the command task is skipped, and ansible-core 2.21.6 still
registers a result for it carrying `stdout: ""`; a string split into loop items
is one item, `""`. So `item['identifier']` subscripts a str, Jinja's getitem
falls back to getattr, and the read is undefined - and because it is CONSUMED as
the dict literal's key, ansible fails arg finalization:

    [ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact'
    failed: Error while resolving value for 'suseconnect_status': object of type
    'str' has no attribute 'identifier'

krikri's engine hands back its hintless undefined for a scalar subscript miss,
which neither raises under the strict probe nor bumps the miss signal, so the
undefined silently became the dict literal's key (rendered as the internal
`"\0u"` key marker) and the task reported `ok`. The run then continued four
tasks further than ansible's before failing somewhere else, so both the block
count and the PLAY RECAP counters diverged.

**Fixture.** The role's two relevant tasks verbatim, in the role's order, with
`gather_facts: false` (neither task uses a fact) and the role's own defaults for
`suseconnect_binary`/`suseconnect_status`. `flags.txt` runs the case with
`--check`, which is what makes the command task skip and the loop item an empty
string; a plain run executes the absent binary and fails earlier instead.
