# #2700 - an until:-retried result keeps ansible_facts, which real drops from the registered result

- Issue: https://github.com/weirdbricks/krikri/issues/2700
- Class: output gap - a retried result's registered keys carry the discovered
  interpreter fact real never puts there

## What diverged

With no `ansible_python_interpreter` pinned, the first module contact makes
real ansible-core discover a Python interpreter and stamp
`ansible_facts.discovered_interpreter_python` (plus its warning) onto the
result. Real's attempt loop merges that fact into the task vars and recreates
the action handler for the retry, so only the loop's FIRST attempt carries
the fact: an `until:`/`retries:` task that runs out retries registers
`warnings` and (for a failing module) `exception` and `attempts`, but no
`ansible_facts`. krikri re-ran discovery on every attempt and registered the
last attempt's fact.

## Root cause

`next_interpreter_discovery_stamp` in
`src/krikri/task_executor/executor_facts_register.cr` only consulted the host
fact store, never the task vars' own `ansible_facts` namespace real's
interpreter resolution reads, so a retry re-stamped and re-committed the
discovery; and the commit a retried attempt made survived into the host
store even though real only applies the FINAL attempt's pending facts.

## Fixture

The issue's repro playbook verbatim: a failing `command:` retried under
`until: false`, then a debug dump of the registered keys. Both engines now
print the interpreter discovery warning once and register exactly
`changed, failed, warnings, exception, msg, rc, attempts, stdout, stderr,
cmd, start, end, delta, stdout_lines, stderr_lines` - no `ansible_facts`.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
