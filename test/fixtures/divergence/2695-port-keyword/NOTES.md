# #2695 - `port:` at play/block/task scope reaches the connection

- Issue: https://github.com/weirdbricks/krikri/issues/2695
- Confirmed against ansible-core 2.21.6

## What diverged

`port:` is a Base FieldAttribute in ansible-core, accepted at play, block
and task scope and inherited nearest-wins (task > block > play). It is
connection state, not a template variable: under a block `port: 2222`,
`debug: var=ansible_port` reports undefined. krikri had no `port` parsing
at all: a play-level one was accepted but ignored, a block-level one was
refused (`'port' is not a valid attribute for a Block`, rc=4), and a
task-level one was read as a second action key (`conflicting action
statements`).

## How the port was observed

There is no second host (and no sshd) here, so the case points the hosting
inventory at 127.0.0.1 with `ansible_ssh_executable=./record-port`, a
stand-in ssh that prints the port it was asked to dial (real passes
`-o Port=N`, krikri `-p N`) and exits 255. Both engines surface that
stderr in the UNREACHABLE message, so the transcript shows the exact
on-the-wire port while the two engines' otherwise different ssh argv stays
out of it. `ignore_unreachable: true` lets one play exercise every scope.

## Case

Play 2201, a block 2211, a task after it back to 2201 (the block value is
not sticky), a nested block 2231/2241 (nearest wins), and a task-level
2221. `expected.out` is real ansible-core 2.21.6's transcript, captured
with `bin/krikri-capture-case test/fixtures/divergence/2695-port-keyword`.
