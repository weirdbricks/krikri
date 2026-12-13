# #2684 - interpreter discovery stays pending while the first module result is a failure

- Issue: https://github.com/weirdbricks/krikri/issues/2684
- Class: output gap - the discovered-interpreter fact and warning vanish from
  results after a failed first module task

## What diverged

With no `ansible_python_interpreter` pinned, the first module contact makes
real ansible-core discover a Python interpreter. Real stores a task's
`ansible_facts` only for a clean result (its strategy applies them in the
success branch), so a FAILED first module task carries the fact and warning
on its own result but does not persist them: the next module task discovers
again and re-stamps both. krikri committed discovery to its fact store and
its "done" set whatever the result was, so from the second module task on
neither the fact nor the warning appeared.

## Root cause

`stamp_interpreter_discovery` in
`src/krikri/task_executor/executor_facts_register.cr` wrote
`@facts[host]["discovered_interpreter_python"]` and added the connection key
to `@interpreter_discovery_done` even when the module result was failed,
skipped or unreachable. Real discards those results' facts, so the store/done
commit now waits for a clean result while the fact still rides the failed
result exactly as real nests it.

## Fixture

The issue's repro playbook verbatim, with NO inventory pinning
`ansible_python_interpreter` (implicit localhost): two failing `command:`
tasks and a debug dump of the second result. Both engines now print the fact
and warning on both failing results and in the registered `r2`, and show the
discovery `[WARNING]` once.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
