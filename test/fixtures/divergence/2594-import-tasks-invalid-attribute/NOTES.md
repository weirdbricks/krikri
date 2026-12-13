# #2594 - an unregistered with_* on import_tasks is an invalid attribute

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` carrying `with_foo:`

**What diverged.** `with_foo` names no installed lookup, so it is not
transformed into a loop; TaskInclude's attribute allowlist refuses it at
load time (rc=4, Origin at the key). krikri treats every `with_*` key as
a loop keyword and silently ran the import.
