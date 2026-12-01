# #2140 - kpg composer (chaos): a bogus php path reported bash's own error, not run_command's

- Issue: https://github.com/weirdbricks/krikri/issues/2140
- Playbook: `000006-multi-composer-chaos` (krikri-playbook-generator)
- Class: output gap (module failure shape and message)

**What diverged.** `executable: /tmp/kpg-work/out3.cfg` (a path that does
not exist on the reference host) with `composer_executable: 17`, under
`--check`. Real fails the task at the module's own help probe with
`{"changed": false, "cmd": "<php> 17 help install --working-dir ...",
"msg": "Error executing command.", "rc": 2, "stderr": "", "stdout": ""}`
and an `[ERROR] ... Module failed: Error executing command: [Errno 2] No
such file or directory: b'<php>'` header. krikri reported the shell's
own `{"changed": false, "msg": "/bin/bash: line 1: <php>: No such file or
directory"}` - no cmd/rc/stdout/stderr keys at all.

**Why.** composer.py builds the argv LIST and calls
`module.run_command(cmd)`, whose Popen execs `argv[0]` (the php path) and
nothing else; a php path the kernel cannot exec raises OSError, which
basic.py's handler turns into `fail_json(rc=ex.errno, stdout='',
stderr='', msg="Error executing command.", cmd=_clean_args(args),
exception=ex)`. The plugin ran the same argv through `bash -c`, so the
missing binary surfaced as bash's exit-127 stderr line - and the
`available_options` step then reported that stderr as the module's msg.
`plugins/composer.cr` now pre-checks the php path with the shared
`RunCommandFailure` helper (the same execve verdict ansible's Popen
sees, ENOENT/EACCES/ENOEXEC) before the shell, exactly as the module's
subprocess would.

**Fixture.** The issue's `Composer #6.0` task verbatim, with the
generator's `/tmp/kpg-work` fixture paths moved under `playbook_dir`
(the corpus may only read inside its own scratch tree) and its
`delegate_to: target2` dropped so it runs on the local host. The php path
is left nonexistent, so both engines stop at the same execve.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 12.5.0 (the collection version
the kpg role-tester round ran; it has to be pinned on
`ANSIBLE_COLLECTIONS_PATH`, since this box's `ansible` package ships a
newer community.general whose composer.py words the same command
differently: `--working-dir=<dir>` before `help`).
