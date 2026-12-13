# #2589 - flatpak_remote review: run_command argv, failure `cmd`, silent failures

- Issue: https://github.com/weirdbricks/krikri/issues/2589
- Class: output gap (the argv the module executes and the failure result's
  keys/values)

**What the review covered.** A differential review of krikri's
`community.general.flatpak_remote` against ansible-core 2.21.6 +
community.general 12.5.0's `flatpak_remote.py`, with a PATH-resolved fake
`flatpak` (`fakebin/flatpak`, run through each task's `environment: PATH`)
so both engines execute identical fake output. Repro playbooks covered:
argspec failures (missing/typed name, method, state, enabled, unsupported
keys, null and container shapes), a missing `flatpak` binary
(`get_bin_path`), absolute/relative/slash/relative-to-cwd executables,
state present/absent, enabled true/false, check mode, remote-list output
shapes (empty, disabled columns, CRLF, exotic line separators) and
non-zero exits with empty/stderr/stdout/signal/invalid-UTF-8 output. Every
shape matched except the divergences fixed below and the signal case noted
at the end.

**What diverged (fixed in `plugins/flatpak_remote.cr`).**

1. **Arguments as executed.** run_command (`expand_user_and_vars`, on by
   default) expands EVERY argv word with
   `os.path.expanduser(os.path.expandvars())` before the exec, so a name of
   `~/remote $HOME` reaches flatpak as `<home>/remote <home>`. krikri
   exec'd the raw text. The module's own `command` key keeps the
   UNEXPANDED argv (`_flatpak_command` builds it before run_command), which
   the fix preserves.
2. **A failing command's `cmd`.** Real builds it with `_clean_args` over
   the EXPANDED argv: `heuristic_log_sanitize` censors URL credentials and
   `PASSWD_ARG_RE` censors `--password=` values, then each word is
   `shlex.quote`d. krikri joined the raw words with `Process.quote`, so a
   credential-bearing URL leaked into `cmd` and a `--password=` name was
   not censored. The shared `RunCommandFailure.clean_args` now quotes with
   `Process.quote` too, because `shlex.quote` escapes an embedded
   apostrophe as `'"'"'` while `Shell.quote_arg`'s POSIX `'\''` spelling is
   equivalent to a shell but not byte-identical in the reported cmd.
3. **A PATH entry ending in `/`.** get_bin_path joins with
   `os.path.join`, which never adds a second separator; krikri's shell
   probe built `<dir>//flatpak`, so the `command` key (and the executed
   path) carried the doubled slash.
4. **A silent non-zero exit.** With `stderr` empty, run_command's
   `stderr.rstrip()` msg is empty, and ansible-core 2.21's task-result build
   refills it: the registered result's msg is the composed
   `Task failed: Module failed: Unknown error.` and the `[ERROR]` block's
   detail is the bare `Unknown error.`. krikri emitted no msg at all.
   Closes the `Module failed.`-only fatal/block the review reproduced with a
   silent (empty-stderr) flatpak exit.
5. **Output that is not valid UTF-8.** 2.21 serializes every module
   response through its strict profile JSON, which refuses the lone
   surrogates `surrogateescape` produced for undecodable bytes: the task
   fails with `Refusing to deserialize an invalid UTF8 string value: ...`
   and none of the module's own keys. krikri shipped the bytes (displayed
   as `?` with its own warning). The plugin now answers through the shared
   `StrictUtf8Response` helper (the same one command/slurp use) on the
   success path, the failure path and the missing-binary msg. The
   remote-list matcher also had to stop regex-splitting raw bytes (Crystal
   raises `UTF-8 error: illegal byte` where Python's surrogate-decoded
   string splits fine): invalid bytes now scrub to U+FFFD, also a
   non-whitespace character, so the column split is unchanged.

**What was verified identical.** All argspec wordings and their
errors[0] order (required before bool type before choices before
unsupported), container-to-Python-`str()` conversion for `name`, `method`,
`state`, `executable` and `flatpakrepo_url`, `state`/`method` choice
ordering, `get_bin_path` resolution order and every missing-binary
wording, check-mode noops with the query results left in
`command`/`rc`/`stdout`/`stderr`, the last-command-wins result dict,
`enabled`/`disabled` parsing (including the `x,disabled` option column and
a one-column line), the `remote-delete --force` and both `remote-modify`
argv layouts, and the `stdout_lines`/`stderr_lines` companions on a failed
run.

**Not pinned here.** A flatpak killed by a signal: real's
`subprocess.returncode` is negative (`rc: -9`), while krikri's
LocalExecutor reports the conventional `128+signal` (`137`). That mapping
is engine-wide (the `command` plugin shows the same shape) and a genuine
exit 137 is indistinguishable from SIGKILL, so it cannot be corrected in
this module; reproducing it needs a fake CLI that signals itself.

**Fixture.** Five plays: existing-remote flows (present/absent, enabled
true/false, check mode), argv expansion and quoting (the fake appends each
exec'd word to `state/ran.txt`, which a debug task prints), failure `cmd`
censoring, a silent failure (`FAKE_FAIL_ON` exits 9 with empty stderr), an
undecodable remote-list (success and failure paths), and a PATH entry with
a trailing slash. `state/binary.txt` carries the invalid bytes; everything
the fake writes stays in the case's scratch copy. `expected.out` was
captured with `bin/krikri-capture-case` from ansible-core 2.21.6; `env.txt`
pins `ANSIBLE_COLLECTIONS_PATH` at the 12.5.0 tree because the capture's
scratch HOME hides the invoking user's `~/.ansible/collections` (the box's
user site-packages carries community.general 13.5.1).
