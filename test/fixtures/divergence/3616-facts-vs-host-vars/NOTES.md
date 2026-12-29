# #3616 - gathered facts overwrite inventory variables, play vars beat facts

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: clean_facts merge after inventory host/group vars and before play
  vars: ordinary gathered facts overwrite inventory vars of the same name,
  and play vars still overwrite gathered facts.

**What diverged.** base_context_a_for and connection_vars'
delegated_base_vars_for filled facts with `||=`, so inventory vars beat
gathered facts. Both now merge facts with overwrite before play vars.
