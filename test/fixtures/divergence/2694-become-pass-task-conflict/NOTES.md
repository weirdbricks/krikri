# #2694 - become_pass is accepted at task scope, where real refuses it

- Issue: https://github.com/weirdbricks/krikri/issues/2694
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`become_pass` is not a `Task` fattribute, so ansible-core's `ModuleArgsParser`
treats it as an action name. Beside a real module it becomes the second action
and refuses the whole playbook at load time:

    [ERROR]: conflicting action statements: become_pass, debug

rc=4, named in task-key order (the first unrecognized key is the action, the
second is the conflict). krikri listed `become_pass` among its special task
keywords, so it swallowed the password and ran the task (exit 0).

## Case

The task-scope refusal. The play-scope shape is its own case
(`2694-become-pass-play-attribute`) because it aborts before any task parses.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2694-become-pass-task-conflict`,
never from krikri's own output.
