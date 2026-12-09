# 2471 - tcharl.kubernetes' undefined `ignore_errors:` variable

- Issue: https://github.com/weirdbricks/krikri/issues/2471
- Role: `tcharl.kubernetes` (ubuntu), round round29946700
- Phase: cold and warm, both identical

## What diverged

`roles/tcharl.kubernetes/tasks/setup-Debian.yml` writes

```yaml
  ignore_errors: "{{ kubernetes_apt_ignore_key_error }}"
```

and nothing in the role defines `kubernetes_apt_ignore_key_error`. Real
`ansible-playbook` post-validates every templated task keyword BEFORE the
module runs, so the task dies there:

```
[ERROR]: Task failed: Error processing keyword 'ignore_errors': 'kubernetes_apt_ignore_key_error' is undefined
...
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Task failed: Error processing keyword 'ignore_errors': 'kubernetes_apt_ignore_key_error' is undefined"}
```

with `failed=1 ignored=0`, and the play stops before `Add Kubernetes
repository.`.

krikri resolved `ignore_errors:` leniently, so the apt task really ran
(the recorded round failed it on `cri-tools`, absent on that host),
printed `...ignoring`, and continued to the next task - a different fatal
msg, a different failing task and `ignored=1` in the recap.

## The rule

Ansible's `TaskContext._record_result` copies `ignore_errors` onto a
result only when the attribute is already a real boolean, and a keyword
whose template failed was never converted - so a task that dies in
keyword post-validation is never ignored, however its `ignore_errors:`
template would have rendered. That is the same rule
`Task#ignore_errors_before_keyword_templating?` already applied to
failures raised BEFORE post-validation (issue #1227); the keyword
failure itself is its other half.

Ordering was live-verified against ansible-core 2.21.6 for this case:
`ignore_errors:` beats an undefined module argument (argument
finalization runs later) and loses to an undefined `no_log:`.
