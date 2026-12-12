# 2611 - cron's registered result, its aliases, and the bytes it leaves

- Issue: https://github.com/weirdbricks/krikri/issues/2611
- Source: self-derived audit (no repro attached): the 2.21.6 `cron.py`
  source read against `plugins/cron.cr`, every candidate reproduced with
  a real `ansible-playbook` 2.21.6 run against a `cron_file` inside a
  scratch directory before fixing.

## What diverged

1. The registered success result carried a `msg`
   ("Cron entry added/updated" / "Cron environment variable ..."),
   a `name` echo and a `state` echo that `ansible.builtin.cron` never
   returns. Its `exit_json` passes only `jobs`/`envs`/`changed` plus
   `diff`/`backup_file`/`cron_file` as applicable. `cron_file` was also
   reported RESOLVED (`/etc/cron.d/<name>`) where the module echoes the
   parameter it was given. Key order follows `res_args` construction
   (`jobs`, `envs`, `changed`, then `diff`, `backup_file`, `cron_file`).
2. The `dom:`/`dow:` argument-spec aliases for `day:`/`weekday:` were
   ignored, so an alias-spelled job rendered `*` in those fields.
3. The special_time-conflict refusal used the pre-2.21 message
   ("You must specify time and date fields or special time.") instead
   of "You cannot combine special_time with any of the time or
   day/date parameters."
4. Changedness followed the rendered text, not `main()`'s rules: a
   no-op on a file missing its terminating newline reported
   `changed: false` where real reports `true` (and rewrites it), and a
   CRLF no-op reported `changed: true` (real keeps `false` and leaves
   the bytes alone) because krikri split on `"\n"` and `rstrip`ped
   trailing newlines. `CronTab.read()` uses `splitlines()` and
   `render()` only appends a missing final newline, so the file keeps
   all but the last blank line and comes back LF only when rewritten.
5. `find_job`'s exact-line fallback was unimplemented: an identical
   unmarked line got a second, duplicate entry appended instead of
   adopting the line (marker inserted above it, or a `#Ansible: None`
   marker renamed). A trailing marker with no line after it was
   deleted on `state: absent` (and unlinked the file) where real's
   scan never matches it and leaves it.
6. Two smaller shapes: updating an existing env variable with
   `insertafter:` naming a missing variable failed where real updates
   in place (`add_env` is never called for an existing variable), and
   a job containing an interior line break missed real's
   "Job should not contain line breaks" warning on the result. The
   emptied-`cron_file` early exit also carried a full diff payload
   without `--diff` where real carries `diff: {}`.

Items the audit checked and found already identical (no change):
invalid minute/hour values are accepted verbatim by both (no
range validation in either), `special_time`/`state` choice refusals,
bad-boolean refusals (the enumeration order is per-process in real
and masked by the corpus), missing-name refusal, check mode,
`disabled:` rendering, duplicate marker/env lines, backup content
(rendered, `/tmp/crontabXXXXXXXX`, kept only on change), and the
`--diff` payloads including the `/dev/null` after-header.

## Case

`playbook.yml` keeps every cron_file inside the scratch directory
(`{{ playbook_dir }}`), so nothing outside the case is touched: an add
and its registered result, an idempotent re-run, the `dom:`/`dow:`
aliases in the file bytes, the special_time refusal, adoption of an
unmarked identical line, the line-break warning, a trailing marker
under `state: absent`, and the emptied-file removal result.

`expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
