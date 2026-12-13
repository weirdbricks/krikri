# 2657 - a BYPASS_HOST_LOOP pause runs for the first host only

- Issue: https://github.com/weirdbricks/krikri/issues/2657
- Playbook: the pause task shape of the round's
  `000020-multi-pause-happy.yml` (krikri-playbook-generator), whose exact
  file was pruned; the same generator shape is preserved verbatim in
  `playbooks/000127-pause-happy.yml`.

## What diverged

`ansible.builtin.pause` (like `add_host`) sets `BYPASS_HOST_LOOP`, and
real's linear strategy folds that into the same `run_once` value it computes
from the `run_once:` keyword: it queues the task for the FIRST host of the
play and breaks out of its host loop, so a two-host play prints one
`Pausing for N seconds` and one `ok:` line, the other hosts get no stats at
all (the recap counts the task only for that host), and a failed one fails
the play for every host. krikri ran the plugin once per host, so the play
printed the console line and an `ok:`/`fatal:` line per host and doubled the
recap counters.

One asymmetry against an explicit `run_once: true` is pinned here too: real
does NOT hand the bypass task's register to the other hosts. Its
`_process_pending_results` reads `run_once` off the task the WORKER pickled,
and the implied form was queued before the strategy set the flag, so the
register stays on the one host that ran it - while the same task with
`run_once: true` does copy it. The `defined=` line shows both hosts.

## What this case pins

Two local hosts (`kpg1`, `kpg2`) and three checks: the console line and
`ok:` appear once, the register is defined only on the host that ran it,
and a pause whose `seconds` cannot convert fails the play for both hosts
(only the host with a result is recapped, and the task after it never
runs). Nothing here touches the machine.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory (`bin/krikri-capture-case`), never krikri's own
output. Its exit code is 2 (the failing pause), which the corpus does not
compare - only the transcript.
