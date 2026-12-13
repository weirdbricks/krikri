# #2594 - nested static imports inherit parent block/import vars

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks: "{{ f }}.yml"` inside a block with `vars:`, and a
  nested import whose path reads the outer import statement's vars

**What diverged.** real's Task.get_vars() walks the parent chain, so a
block's vars: and an outer import statement's vars: reach the nested
import's path. krikri handed only the role/play context, raising
"'f' is undefined" where real loaded the file.
