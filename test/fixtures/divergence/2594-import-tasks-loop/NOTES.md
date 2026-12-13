# #2594 - a loop on import_tasks is a load-time parser refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: a static `import_tasks:` statement carrying `loop:`

**What diverged.** ansible-core checks `task.loop` right after
TaskInclude.check_options and refuses the whole playbook with
"You cannot use loops on 'import_tasks' statements." (rc=4, Origin at
the statement). krikri ignored the keyword and ran the imported tasks
once. The same check covers every registered `with_*:` lookup form and
runs in role, play and handler task lists.
