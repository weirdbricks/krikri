# #2593 - sysvinit replays its command strings through a shell

- Issue: https://github.com/weirdbricks/krikri/issues/2593
- Class: behaviour (spawned argv and result shape)
- Found by: a parity review of `ansible.builtin.sysvinit` against ansible-core
  2.21.6, after the module came back divergent in kpg-playbook discovery

## What diverged

sysvinit builds every command with raw `%` interpolation (`"%s %s %s" % (script,
doit, args)`, `"%s %s defaults" % (update-rc.d, name)`) and hands the string to
`module.run_command`. That method does NOT run a shell: `basic.py` shlex-splits
the string into argv, expands each word with
`os.path.expanduser(os.path.expandvars(word))` and `execve`s the result with
`shell = False`. krikri passed the same string to a shell, so an `arguments:`
value became shell syntax again:

```
arguments: "'$SI2593_ARG' star=* seq=a; echo injected"

real   : arg=<from-task-env> arg=<star=*> arg=<seq=a;> arg=<echo> arg=<injected>
krikri : arg=<$SI2593_ARG>  arg=<star=<cwd entries>> ... then runs `echo injected`
```

`daemonize:` has the same split but NO expansion (`service.py` only
shlex-splits there), so a daemonized `"$SI2593_ARG"` stays literal:

```
real   : arg=<$SI2593_ARG>
krikri : arg=<from-task-env>
```

The same mismatch decided the module's own failure paths, all of which real
reaches from inside `run_command` (so no sysvinit result dict rides along):

- an unterminated quote makes `shlex.split` raise, and real fails with
  `Invalid command syntax in run_command: No closing quotation`;
- a script that exists but is not executable makes the exec fail, and real
  fails with `Error executing command.` plus
  `rc=13, cmd="<script> start", exception="[Errno 13] Permission denied: b'<script>'"`.

Two more Python/Crystal truthiness gaps came out of the same review:

- `if pattern:` is falsy for the empty string, so `pattern: ""` still runs the
  status command and a stopped service reports `changed`; a Crystal string is
  truthy even when empty, so krikri took the `ps` path and reported `ok`.
- `time.sleep()` raises `ValueError` for a negative delay, and sysvinit has no
  handler: `state: restarted, sleep: -1` runs the stop verb and then crashes
  the module with `Task failed: Module failed: sleep length must be non-negative`.
  krikri skipped the sleep and reported `changed`.

## Fixture

`si2593-init` is a stand-in SysV init script that prints its argv verbatim, so
the dump records exactly which words each engine spawned it with. Every task
reaches it through an absolute `name:` (`get_sysv_script` uses such a name
verbatim), so no file under `/etc/init.d` is read or written and no real
service is touched; the script's own state file stays in the scratch tree.
`si2593-noexec` is the same script with the executable bit cleared, which is
all real needs to reach its `Permission denied` path.

Tasks that must reach a `start` verb pass an absent `pattern:` so their status
verdict does not depend on whether the host has the `service` wrapper; the
`pattern: ""` task runs first, while the state file is still absent, for the
same reason.

## Not covered

`daemonize: true` against a script that cannot be exec'd makes real's forked
helper die before it pickles its result, so the module process raises
`EOFError: Ran out of input` and the controller reports
`Module result deserialization failed: No start of json char found` with a
full Python traceback and temp paths in `module_stderr`. That transcript can
never be byte-identical (the temp paths differ on every run), so it stays out
of the corpus.
