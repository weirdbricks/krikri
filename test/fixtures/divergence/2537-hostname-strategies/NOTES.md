# #2537 - hostname strategies and str-param conversion

- Issue: https://github.com/weirdbricks/krikri/issues/2537
- Class: output gap (wrong/missing wording and missing strategies)

**What diverged.** Live probes against ansible-core 2.21.6 showed
krikri differing from real on: `use: generic` (krikri's invented
explanation vs real's bare "Task failed: Module failed." crash brief);
`use: freebsd`/`openbsd`/`solaris` (krikri refused every non-Linux
strategy with an invented message where real runs the strategy's
`hostname` command/file reads on Linux too - freebsd/openbsd succeed
in check mode, solaris fails on the missing /usr/sbin/svccfg with the
shell's rc=127 text); an explicit null `name:` (krikri reported
"missing required arguments: name" where real's check_type_str
converts None to "" and proceeds); a dict/list `name:` (krikri echoed
compact JSON / "a,b" where real echoes Python's str() repr
"{'a': 'b'}"); a dict/list `use:` (krikri echoed the raw wire in the
choices failure where real echoes the repr); and the diff dict's key
order (real registers after-before, krikri before-after). The
openrc missing-hostname-line failure likewise moves from krikri's
invented text to the bare crash brief real renders.

**Fixture.** Minimal check-mode repros against localhost; every task
registers and dumps its result so the transcript pins both the
[ERROR] chain and the registered shape. `expected.out` was captured
from real ansible-core 2.21.6 via `bin/krikri-capture-case` with the
capture environment pinned in `env.txt`. The freebsd/openbsd/solaris
real-mode set order, the systemd hostnamectl order, and the
missing-binary shapes are covered by plain regression specs instead:
they need stub `hostname`/`hostnamectl` binaries (the live hostname
is never mutated), which an in-process corpus case cannot offer. A
plain-string list `use: [systemd]` still differs - the comma-joined
wire is indistinguishable from the string "systemd" engine-wide (the
marked-member and dict forms above do replay).
