# #2594 - a with_*: loop keyword with no value on import_tasks

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` carrying `with_items:` with a null value

**What diverged.** Task._preprocess_with_loop raises plain AnsibleError
before the import's own loop check (rc=1, Origin at the statement):
"you must specify a value when using with_items". krikri ignored the
empty keyword and ran the import. The same ordering check covers
"duplicate loop in task: <lookup>" when a with_*: follows Loop.
