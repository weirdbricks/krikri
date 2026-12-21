# 3171 - HomeSecExplorer.gitlab async timeout result omits changed:false

- Issue: https://github.com/weirdbricks/krikri/issues/3171
- Role: HomeSecExplorer.gitlab (1.0.1), task "Install GitLab"

## What diverged

The role's `ansible.builtin.package` install ran with `async: 300, poll: 5`
and hit the async timeout. ansible's callback dump of the resulting
`Timeout exceeded` record carries `"changed": false` (UnifiedTaskResult
always exports `changed`, defaulting to false), while krikri's wrapped
async result omitted the key because the job record itself has no `changed`
and the failed-result controller backfill skipped it.

## What this case pins

The playbook seeds async_wrapper's exact timeout record (`msg`, `failed`,
`child_pid`, no `changed`) in the case's own `$HOME/.ansible_async` and
polls it with `async_status`, reproducing the failing task's result shape
in-process. Real ansible prints `"changed": false` in the fatal dump;
krikri must match. The poll-loop wrapper path (`async_status_wrapped_result`)
is pinned separately by test/integration/async_timeout_output_shape_test.cr.
