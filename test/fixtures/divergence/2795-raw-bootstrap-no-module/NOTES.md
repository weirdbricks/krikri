# #2795 - raw must run over the connection, not a staged plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2795
- Class: wrong dispatch (raw was aliased to `ansible.builtin.shell`)

**What diverged.** `raw:` is an action plugin with no module side. Its
`run()` hands `_raw_params` straight to `_low_level_execute_command`, so the
ssh (or local) connection runs the command itself: nothing is transferred
and nothing has to be executable on the target. That is the whole point of
`raw:` - bootstrapping a host that cannot run modules yet. krikri aliased the
name to the shell plugin binary, so the task uploaded and executed
`plugins/shell` on the target. Provisioning a fresh Debian 13 server with a
dynamically linked krikri, the role's first task

    ansible.builtin.raw: apt-get update -qq && apt-get install -y -qq libyaml-0-2 libgmp10

failed with `Plugin execution failed on remote` because the uploaded binary
could not load `libyaml-0.so.2` - the very library the command was meant to
install. Real ansible-playbook 2.21.6 runs `apt-get` directly and succeeds
(or fails only on apt's own output).

**Fix.** `TaskExecutor#execute_raw_direct` builds real's command line - the
become wrapper first, then the task's `executable: -c` wrap when set - and
runs it with `ssh -tt` for a remote connection or `/bin/sh -c` locally,
returning the connection's own rc/stdout/stderr as the result. No plugin
binary is resolved, uploaded or executed, and the pre-upload pass skips raw
tasks. `raw:` + `async:` now also gets ActionBase.run's own refusal
("This action (raw) does not support async.") instead of silently launching
a job.

**This case.** The issue's task YAML verbatim, with `apt-get` replaced on
PATH (via `env.txt`) by a stub that prints on both streams and exits 100, so
the exact transcript of the bootstrap command is replayed without mutating
the test host. `expected.out` was captured from real ansible-playbook
2.21.6 via `bin/krikri-capture-case`. The part of the repro that genuinely
needs a host where no plugin can run (a missing `libyaml`, a noexec tmpdir,
a different libc) cannot be expressed in-process: it is listed in
`test/fixtures/divergence/live/cases.txt` for a real-host round. The
dispatch path itself - raw succeeding with no `plugins/` directory beside
the binary at all - is pinned by
`test/integration/raw_direct_dispatch_test.cr`.
