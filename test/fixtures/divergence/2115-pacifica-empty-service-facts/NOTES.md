Issue: https://github.com/weirdbricks/krikri/issues/2115

Role: pacifica.ansible_pacifica (rocky), round 1796067942, cold and warm.

The role's own vars.yml registers `vars_result` from `include_vars` looped
over `pacifica_enabled_services` (default `[]`), and facts.yml's first task
merges it with
`vars_result.results | items2dict(key_name='item', value_name='ansible_facts')`.
A zero-item loop makes real ansible register
its "No items in the list" aggregate (`changed`/`failed` false, `results: []`,
both reason keys, `skipped: true`), so items2dict yields `{}` and the task is
`ok`. krikri's include_vars empty-loop path printed the skipping line and
registered nothing at all, so that set_fact died with "'vars_result' is
undefined" and the play aborted there instead of running on to the role's
package install.

The case trims the role to the tasks the failure needs: vars.yml's Pacifica
Service Vars task and facts.yml's three set_fact tasks, with the role's
defaults carried verbatim. Gathering facts is off because vars.yml's other
include_vars task reads ansible_distribution and is not part of this trigger.
