# #2594 - extra-vars outrank play vars in an import path

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks: "{{ f }}.yml"` with f overridden by `-e`

**What diverged.** real's get_vars applies -e/--extra-vars last, so the
static import path resolves through the extra var even when a play var
has the same name. krikri did not pass extra-vars into the parse-time
context and raised "'f' is undefined".
