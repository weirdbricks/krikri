# #2932 - a non-mapping task-list entry

- Issue: https://github.com/weirdbricks/krikri/issues/2932
- Task: a play/role/block task list containing a bare scalar entry

**What diverged.** load_list_of_tasks asserts each entry is a dict; the
wrapped parser error names the implicit block's Python repr under an
`<unknown>` Origin (rc=4). krikri warned per entry ("Task must be a YAML
mapping") and exited 0.
