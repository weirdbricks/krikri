# #2490 - ngine_io.vernemq: the VerneMQ EULA prompt's read sees EOF instead of waiting

- Issue: https://github.com/weirdbricks/krikri/issues/2490
- Role: `ngine_io.vernemq` 1.0.0 (rocky), split off #2485 whose rpm-install fix
  was verified and merged; this divergence survived it.
- Class: result shape (rc 2 "Product license not accepted. Stopping." against
  real's rc 1 "Timed out waiting for an answer."), same task result everywhere
  else.

## What diverged

`roles/ngine_io.vernemq/tasks/main.yml:52`:

```yaml
- name: Check config VerneMQ
  ansible.builtin.command: vernemq chkconfig
  changed_when: false
```

`vernemq` is the node_package runner, and before it does anything it sources
`/usr/lib64/vernemq/lib/env.sh`, whose EULA gate prints the license notice and
asks for an answer:

```sh
read -r -t 10 -p "Do you accept the product license (yes/no)? " input
if [ "$?" -gt 128 ]; then ... "Timed out waiting for an answer." ... exit 1; fi
case $input in
    "yes") ... ;;
    "no")  ... exit 1 ;;
    *)     "Product license not accepted. Stopping."; exit 2 ;;
esac
```

Real ansible's child waits out the ten seconds and takes the timeout branch
(rc 1); krikri's read returned at once with nothing, took the `*)` branch and
failed with rc 2 - and a 0.003s `delta` against real's ten.

## Why

stdin is an sshd pty on a remote dispatch: ansible's ssh connection asks for
`-tt` on exactly the module invocations that carry no `in_data`
(`plugins/connection/ssh.py`: `if not in_data and sudoable and use_tty`), keeps
its own end of that channel open without ever writing to it, and
`AnsibleModule.run_command` passes `stdin=None` when the task sets no `stdin:`,
so the child inherits that terminal. Its line settings are the usual platform
defaults - canonical, `echo`, `min = 1` - so `read -t 10` waits and its alarm
wins, which is what bash reports as 142.

This engine never asks ssh for a pty (it would corrupt the JSON result
protocol), so `ControllingTty` manufactures one on the target, and its slave is
what `command:` hands the child as fd 0. That slave had been configured with
ICANON cleared and `VMIN=0`/`VTIME=0`, on the theory that real's controller
stdin is closed and a read there sees EOF at once. With `VMIN=0` the read
returns 0 (EOF) without waiting, so bash's `read -t` fails immediately with 1,
`$?` is not `> 128`, and the script falls through to its empty-answer branch -
the whole divergence.

Confirmed on a replica of the round's transport (a `localhost/krikri-rt-rocky`
container with sshd, the same `become: true` play, the real `env.sh` gate as the
`vernemq` stand-in): before the fix real ansible gave `rc 1`/"Timed out waiting
for an answer." and krikri `rc 2`/"Product license not accepted. Stopping.";
after the fix both transcripts are byte-identical, and a probe task shows the
child's `stty -a` now matching real's (`min = 1`, `isig icanon iexten echo`,
`read -t 2` = 142, `cat` still blocking).

## The fix

`ControllingTty` now leaves the pty slave on the line settings `posix_openpt`
gave it - the same defaults sshd's `-tt` pty runs with - instead of clearing
ICANON/ECHO and setting `VMIN=0`. `plugins/command.cr` already hands that slave
to a remote `command:` child as its stdin; nothing else changed.

## Case

`playbook.yml` is the role's failing task with the role's host-state steps
(rpm install, `/etc/vernemq/vernemq.conf`, the service) left out: the
divergence is VerneMQ's own gate, which every `vernemq <command>` sources before
anything else, so the case ships that gate as `vernemq` beside the playbook and
puts it on PATH the way the role's task finds the real binary.

**Caveat.** This in-process recording cannot discriminate the fix: with
`ansible_connection=local` ansible-core's local connection plugin runs the
module with `stdin=subprocess.PIPE` and closes it in `communicate()`, so neither
engine's child sees a terminal and both transcripts are the same "not accepted"
shape (the capture and the replay differ in nothing). The fd 0 contract itself
is pinned in `test/unit/controlling_tty_test.cr` ("gives a remote command: child
a tty on stdin whose reads wait for an answer"), which drives the real plugin
with `__krikri_remote_tty` and asserts bash's `read -t` reports a timeout (142)
rather than an EOF (1). The real-host evidence is the live row for issue 2490 in
`test/fixtures/divergence/live/cases.txt`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
