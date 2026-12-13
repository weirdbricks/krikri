# #2694 - become_pass is accepted at play scope, where real refuses it

- Issue: https://github.com/weirdbricks/krikri/issues/2694
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`become_pass` is not a field on any ansible-core playbook object. It is only
the CLI/connection `ansible_become_password` option. Real's
`Base._validate_attributes` walks a play's keys against `Play.fattributes` and
refuses the first unknown one at load time:

    [ERROR]: 'become_pass' is not a valid attribute for a Play

rc=4, the Origin at the key. krikri had no play-key validation at all, so it
ignored the key and ran the play (exit 0).

## Case

The play-scope refusal. A play-scope failure aborts at load, so the task-scope
shape is its own case (`2694-become-pass-task-conflict`).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2694-become-pass-play-attribute`,
never from krikri's own output.
