# 2617 - cronvar's registered result, its backup, and the bytes it leaves

- Issue: https://github.com/weirdbricks/krikri/issues/2617
- Source: kpg (krikri-playbook-generator) discovery, `cronvar` rows in the
  `kpg_playbook` table (4 of 73 divergent in five weeks); the round's own
  results directories were gone, so this case was built from the module
  source plus a local repro against ansible-core 2.21.6.

## What diverged

Every difference below was reproduced at HEAD with a real `ansible-playbook`
2.21.6 against a cron_file inside a scratch directory, and is visible in one
transcript or in the file bytes left behind:

1. The registered result carried a success `msg` ("Cron variable
   added/updated/removed" / "Cron variable already up to date") and an echo
   of `name` that `community.general.cronvar` never returns - its
   `exit_json` passes only `vars`/`changed` plus `cron_file`/`backup_file`.
   The user-crontab path also echoed `state`.
2. `cron_file` was reported RESOLVED (`/etc/cron.d/<name>`) where the module
   echoes the parameter it was given, so a relative `cron_file` registered
   a different value. (Not visible in this case: writing a relative
   cron_file needs root; verified separately under `unshare -rm` with a
   tmpfs over /etc/cron.d.)
3. `backup: true` wrote `<cron_file>.<serial>.<timestamp>~` BESIDE the
   crontab - an extra file in /etc/cron.d that the kpg state snapshot sees -
   where the module uses `tempfile.mkstemp(prefix="cronvar")`:
   `/tmp/cronvarXXXXXXXX`, 0600, holding the pre-change rendering, kept only
   when the task changed something (and created even when the cron_file does
   not exist yet, as an empty file).
4. Rewriting a crontab re-rendered its lines differently: krikri collapsed a
   file's trailing blank lines and kept CRLF line endings, because it split
   on "\n" and `rstrip`ped every trailing newline. `CronVar.read()` uses
   `str.splitlines()` and `render()` only appends a missing final newline, so
   the file keeps all but the last blank line and comes back with LF.
5. On the user-crontab path, `crontab -l`'s own header lines
   (`# DO NOT EDIT...`, `# (/tmp/crontabXXX installed on ...)`,
   `# (... version ...)`) were copied back into the installed crontab, and a
   `crontab -l` exit status above 1 was treated as "no crontab yet" instead
   of the module's uncaught "Unable to read crontab" failure. `-u <user>`
   was also passed even when the named user is the account the module runs
   as, which crontab(1) refuses.
6. `CronVar.__init__` resolves `crontab` with `get_bin_path(required=True)`
   even for cron_file runs, so a target without the binary fails before the
   parent-directory and missing-value checks; krikri wrote the file without
   ever looking for it.

Items 5 and 6 need a `crontab` binary (a shim for 5) and are covered by the
cronvar integration specs instead of this transcript.

## Case

`playbook.yml` keeps every cron_file inside the scratch directory
(`{{ playbook_dir }}`), so nothing outside the case is touched: a seeded
crontab with blank lines and a CRLF ending, the change, the resulting bytes
via `cat -A`, a `backup: true` change with its mkstemp path masked to
`<BACKUP>` (the eight random characters are per run) and the backup's
content, a `state: absent` against a nonexistent cron_file, and a task-level
`check_mode: true` to pin the skip shape.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
