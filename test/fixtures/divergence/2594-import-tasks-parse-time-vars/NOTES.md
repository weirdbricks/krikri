# #2594 - static import paths see load-time play variables

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks: "{{ f }}.yml"` with f from play vars, a
  vars_files entry, the playbook_dir magic var and the statement's own
  vars:

**What diverged.** real templates a static import path with
VariableManager.get_vars(play=play, task=task): magic vars, play vars,
vars_files, task vars. krikri passed only role defaults/vars, so all of
these raised the "Error when evaluating variable in import path" refusal
(rc=4) where real ran the imports.
