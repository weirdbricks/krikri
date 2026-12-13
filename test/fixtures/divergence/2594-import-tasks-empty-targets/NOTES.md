# #2594 - falsy imported task documents are empty includes, not errors

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` targets that are an empty list/mapping, `false`
  or comment-only

**What diverged.** real's `if not data` is Python truthiness, so every
falsy document warns "file ... is empty and had no tasks to include" and
continues. krikri only handled a nil document: `[]` was silently
accepted without the warning, while `{}`/`false` fell into its
non-list "Warning: Skipping task" path (stdout, wrong wording, still
exit 0).
