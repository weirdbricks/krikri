# #2561 - kernel_blacklist: state-set is_blacklisted and wrapped OSError failures

- Issue: https://github.com/weirdbricks/krikri/issues/2561
- Class: behaviour - the registered result's `is_blacklisted` value, the
  failure surface/message for filesystem errors, and a leftover backup file

## What diverged (all live-verified against ansible-core 2.21.6 +
community.general 12.5.0, the release `data/argspecs.json` pins)

**`is_blacklisted` was re-matched instead of state-set.** The module's
StateModuleHelper handlers assign `is_blacklisted` (present sets true,
absent sets false); krikri re-ran the stripped-line match over the final
lines. For a name whose written line cannot round-trip that match the two
disagree:

```
name: ""         real: is_blacklisted=true, lines=["blacklist "]   krikri: false
name: "trail "   real: is_blacklisted=true, lines=["blacklist trail "]  krikri: false
name: "nbmod " (trailing NBSP): real true, krikri false
```

And because the entry never matches again, every rerun appends another
(one real transcript shows two `blacklist ` lines after two runs; the
first of them rstrips to `blacklist` on the next read).

**Every OSError outside the missing-parent case crashed generically.**
Only a missing parent directory was wrapped as
`Module failed with exception: [Errno 2] ...`; everything else fell
through to `Plugin execution failed: ...` with no state surface:

- `blacklist_file: ""` (or null, coerced to "") - real: wrapped
  `[Errno 2] No such file or directory: ''` with the init-time surface
  (name/state/filename only, in output/vars and spread).
- parent is a regular file - real: `[Errno 20] Not a directory: ...`;
  krikri hardcoded Errno 2 for every missing parent.
- blacklist_file is a directory - real: `[Errno 21] Is a directory: ...`.
- unreadable file (mode 0000) - real: `[Errno 13] Permission denied: ...`.
- read-only file (mode 0444) on a rewrite - real fails at the write with
  the quit-time surface (post-state `lines`/`is_blacklisted` in
  output/vars/spread, the lines diff under `--diff`) AND leaves its
  timestamped backup behind, because the exception bypasses exit_json
  and the registered cleanup never runs. krikri left no backup and
  reported a generic crash.
- read-only directory (backup cannot be created) - real fails BEFORE
  writing with `Could not make backup of '<file>' to '<file>.<pid>.<ts>~'.`
  and leaves the file untouched; krikri wrote successfully.

**Successful rewrites back up and clean up.** `__quit_module__` calls
`backup_local` before writing and deletes the backup on exit; krikri
never backed up. The backup name (`<file>.<pid>.<YYYY-MM-DD@HH:MM:SS>~`,
pid-shaped serial per the plugin daemon), its preserved mode, and the
backup-failure wording are pinned in-process by
`test/integration/kernel_blacklist_test.cr` - the pid/timestamp make the
backup-failure message unreplayable byte-for-byte, so that one task is
not in this case's transcript.

## What did NOT diverge (probed, identical)

Argspec surface (missing name, int/bool/float/list/null/empty names,
state int/bool/empty/uppercase/null, blacklist_file int/null, error
precedence missing > choices > unsupported); duplicates (present no-op,
absent removes both); comment-only mentions; CRLF seeds (matched, and
rstripped to LF on rewrite); missing trailing newline; NBSP separator
and NBSP-in-name (Python `\s`/strip and Crystal agree); tab separator;
newline-in-name; blank lines; non-UTF-8 bytes (both engines carry the
byte through); unicode names; check mode (missing-file creation, diff
payloads incl. empty-diff-on-unchanged and failure shapes under
`--diff`); symlinks (to missing target, to a directory); relative
`blacklist_file`.

## What this case pins

K1/K1b (empty name + rerun re-append), K2 (trailing-space name), K3
(empty blacklist_file), K4 (file parent, Errno 20), K5 (directory,
Errno 21), K6 (unreadable, Errno 13), K7 (read-only write failure +
untouched file), K9 (successful rewrite, no backup left), K10
(duplicates). Every path is redirected under the scratch tree; the real
`/etc/modprobe.d` is never touched.

**Host requirement.** K6/K7 need permission bits to bind, so the replay
skips as root. `envcoll/` pins community.general 12.5.0 (the release
`data/argspecs.json` and the plugin port target).
