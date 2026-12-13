# #2594 - import-line vars are parent vars, not overrides

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` with `vars:` around tasks that define the same
  name themselves

**What diverged.** real gives the import line's vars to the imported
statements as a parent block, so a child task's own `vars:` (or its
block's `vars:`) wins the collision. krikri copied the import's values
over the child's, printing `v=import` where real prints `child`/`block`.
The imported file's other tasks (set_fact) still see the import value.
