# #2594 - a nested static import path sees runtime include vars

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `include_tasks: dyn.yml` with `vars: {f: two}`, where dyn.yml
  does `import_tasks: "{{ f }}.yml"`

**What diverged.** real loads the included file with
get_vars(play=play, task=included_task), so the include statement's vars
and the play's vars reach the nested static import's path. krikri
parsed included files with no load-time var context and failed the
include with "'f' is undefined".
