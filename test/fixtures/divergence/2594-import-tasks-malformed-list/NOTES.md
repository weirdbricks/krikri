# #2594 - an imported task list with a non-mapping entry

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` target containing bare scalars

**What diverged.** load_list_of_tasks asserts each entry is a dict; the
wrapped parser error names the whole list's Python repr under an
`<unknown>` Origin (rc=4). krikri warned per entry ("Task must be a YAML
mapping") and exited 0.
