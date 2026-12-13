# #2693 - the Block attribute allowlist does not mirror real's Block.fattributes

- Issue: https://github.com/weirdbricks/krikri/issues/2693
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

Real's `Block.fattributes` (ansible-core 2.21.6) does not include
`become_pass` - it is not a field on any playbook object; it is the
CLI/connection `ansible_become_password` option. A `block:` that writes it is
refused at load with

    [ERROR]: 'become_pass' is not a valid attribute for a Block

rc=4, the Origin at the key. krikri carried `become_pass` on its block
allowlist and silently dropped the password, running the play (exit 0).

Real 2.21.6 also refuses `become_pass` at play scope ("not a valid attribute for
a Play") and treats it as an unknown action at task scope ("conflicting action
statements: become_pass, debug"); those scopes are outside this issue and were
left untouched.

## Case

This case pins the block refusal only. The issue's other divergence shape -
`port:` on a block, which real ACCEPTS (exit 0) because `port` is a Base
connection fattribute - is deliberately not fixed here: krikri has no `port`
keyword at play/block/task scope at all, and accepting it without threading it
through connection resolution would only turn a loud refusal into a silently
ignored connection keyword. See the fix report / issue for that limit.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2693-block-attribute-allowlist`,
never from krikri's own output.
