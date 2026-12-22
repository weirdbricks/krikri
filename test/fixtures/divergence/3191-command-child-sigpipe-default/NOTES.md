# Issue #3191: command/shell children must start with default SIGPIPE

- Issue: https://github.com/weirdbricks/krikri/issues/3191
- Role: `LIP-Computing.ansible-role-nvidia` (also hit by the command/shell
  broken-pipe tasks in the minimal repro)
- Class: spawned command children inherited SIGPIPE=SIG_IGN

## What diverged

Crystal's runtime ignores SIGPIPE in every process (and krikri does too in
`src/krikri/stdio_pipe_guard.cr`), and POSIX preserves an ignored signal
across exec. Every child spawned by `Process.new` therefore got
SIGPIPE=SIG_IGN, so a pipe writer saw EPIPE instead of being killed by
SIGPIPE: `command: /bin/sh -c "yes | head -n 1"` reported
`yes: standard output: Broken pipe` on stderr where real ansible reported
empty stderr, and a `set -o pipefail` pipeline exited 1 instead of 141.

Real ansible's module process (CPython) ignores SIGPIPE too, but
`AnsibleModule.run_command` spawns through `subprocess.Popen` with its
default `restore_signals=True`, which sets SIGPIPE/SIGXFSZ back to SIG_DFL
in the child.

## Fix

`src/krikri/child_signal_defaults.cr` hooks the forked child just before
exec (`Crystal::System::Process.try_replace`) and restores the default
disposition of SIGPIPE and SIGXFSZ (and SIGXFZ where it exists), leaving the
parent's ignored SIGPIPE untouched for krikri's own stdout handling.

## Case adaptations

- `playbook.yml` is the issue's repro adapted to localhost with
  `inventory.ini` pinning the interpreter on the `[local]` host.
- `expected.out` is a real ansible-core 2.21.6 capture
  (`bin/krikri-capture-case`, exit 0).
