# #2695 - an ansible_port variable outranks the `port:` keyword

- Issue: https://github.com/weirdbricks/krikri/issues/2695
- Confirmed against ansible-core 2.21.6

## What diverged

The ssh connection plugin resolves its `port` option from its `vars:` list
(`ansible_port`, `ansible_ssh_port`) BEFORE its `keyword:` list (`port`),
so a variable wins over a play/block/task keyword. The keyword is only the
fallback. The stand-in ssh prints the dialed port (see the sibling
`2695-port-keyword` case); with `ansible_port=2202` in the inventory, both
a play-level 2201 and a task-level 2221 must still dial 2202.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2695-port-keyword-vs-var`.
