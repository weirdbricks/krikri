# #2615 - command's never-started exec shapes, chdir result order, empty argv, undecodable output

- Issue: https://github.com/weirdbricks/krikri/issues/2615
- Class: `ansible.builtin.command` result shapes (kpg divergence review)

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`). Four separate divergences, all reproduced at
`main` @ dc23e4f32 and all in `plugins/command.cr` / the shared
`RunCommandFailure` helper:

1. **ENOEXEC on a relative argv[0].** The exec pre-check that reproduces
   `Popen`'s `[Errno 8] Exec format error` only trusted an ABSOLUTE path, so
   `command: ./sub/empty.sh` (a zero-byte file with the exec bit, exactly
   what a failed `bzip2 -dc > restic` leaves behind) fell through to
   Crystal's `execvpe` `/bin/sh` compatibility fallback: krikri printed
   `changed: [localhost]` and exited 0 where real fails with rc 8. The probe
   now resolves a relative path where the child would - the task's `chdir:`
   when it has one, the module process's own cwd otherwise.
2. **The chdir-failure result's key order.** `{{ r | to_json }}` on the
   registered failure showed `cmd` before `stdout`; real keeps command.py's
   own dict order (`stdout, stderr, cmd`, then `start/end/delta`) and lets
   the controller append the derived `stdout_lines/stderr_lines` last.
3. **A spawn failure's reported `cmd`.** Real reports `_clean_args(args)`
   over the *expanded* argv with each token through `heuristic_log_sanitize`
   and a `--password`-style value censored, then shlex-quoted - so
   `command: /bin/does-not-exist-2615 --password=sekrit` reports
   `"/bin/does-not-exist-2615 '--password=********'"` and
   `command: "~/nonexistent-2615 $HOME/y"` reports the expanded paths.
   krikri reported the task's own unexpanded, unmasked spelling.
4. **Empty argv and undecodable output.** `argv: []` reaches `Popen([])`,
   whose `IndexError` run_command's generic exception branch reports as rc
   257 `list index out of range` (krikri said Crystal's "Empty enumerable"),
   and 2.21 serializes a module response through its strict profile JSON,
   which REFUSES the lone surrogates an undecodable byte becomes - so
   `command: cat <binary>` fails with
   `Refusing to deserialize an invalid UTF8 string value: ...` instead of
   returning krikri's mojibake text.

`expected.out` was captured from ansible-core 2.21.6, never from krikri.

Still divergent for this module and NOT fixed here (reported on the issue):
`command:` with the internal `_uses_shell: true` param - real runs the cmd
through a shell (`cmd` stays the string), krikri ignores the flag and
shlex-splits it; and `shell:`'s identical undecodable-output case, which
real refuses the same way (`shell.py` is command.py with `_uses_shell`), so
that one needs the same treatment in `plugins/shell.cr`.
