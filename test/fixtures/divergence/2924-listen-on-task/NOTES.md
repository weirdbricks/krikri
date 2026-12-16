# #2924 - listen: on a plain task was accepted and the task ran

- Issue: https://github.com/weirdbricks/krikri/issues/2924
- Class: behaviour (load-time refusal, rc 4)

**What diverged.** A plain task carrying `listen:` was accepted and ran
(rc 0) because `listen` was listed in `SPECIAL_KEYS`, which is consulted for
every task; ansible-core treats `listen` as a Handler-only FieldAttribute
(`Task.fattributes` has no `listen`) and refuses the playbook at load time
with `'listen' is not a valid attribute for a Task`, the
`invalid_task_attribute_failed` suppression hint and the Origin at the key
(rc 4, nothing on stdout).

**Why.** The parser now validates `listen:` only where the task class is
`Task`: handlers keep it, while plain tasks raise the same
`InvalidTaskAttributeError` real's `Base._validate_attributes` produces.
