# 2074 - copy: a loop's same-second backups overwrite each other

- Issue: https://github.com/weirdbricks/krikri/issues/2074
- Playbook: krikri-playbook-generator `000028-multi-cron-chaos`
  ("Copy #28.1"), kpg class `cron: state, chaos: WrongType on t0:job`
- Class: host state - identical stdout, different backups left on disk

**What diverged.** The task loops fixture files over one 0440
destination with `backup: true`, delegated to a single target. Both
engines printed the same `changed` lines, but the reference hosts ended
up different: real ansible left one backup per iteration (files named
`dest-0440.txt.<pid>.<timestamp>~`), krikri left only the first one. The
state diff showed the missing backups and a single surviving hash where
ansible had one per iteration.

**Why krikri had it wrong.** Ansible's `backup_local` names a backup
after the pid of the python process that ran the module - a fresh
process for every task and loop iteration - which is what keeps two
backups of one dest taken in the same second from colliding. krikri's
persistent plugin daemon serves a host's whole play from one process, so
`Process.pid` was identical for every iteration, and with the
timestamp's one-second resolution every iteration computed the same
backup path. The later `File.copy` then either overwrote the earlier
backup or (with the 0440 backup the issue had) failed silently, leaving
a single backup behind.

**Fix.** `Krikri::PluginInvocation.serial` returns a pid-shaped number
that is unique per module invocation inside the daemon (pid plus a
per-process counter), and every plugin that names a timestamped backup
uses it in place of `Process.pid`.

**Fixture.** The failing task with localhost and scratch-relative
src/dest, four loop iterations and a pre-seeded 0440 destination. The
divergence is host state, not output, so the trailing `find`/`debug`
pair prints the backup files' sizes into the transcript - one entry per
iteration. `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6.
