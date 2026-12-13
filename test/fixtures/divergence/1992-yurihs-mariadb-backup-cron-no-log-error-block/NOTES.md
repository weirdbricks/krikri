# #1992 - yurihs.mariadb_backup: a failed no_log cron task loses its [ERROR] block

- Issue: https://github.com/weirdbricks/krikri/issues/1992
- Role: `yurihs.mariadb_backup` (ubuntu), round `logs___1795896306`
- Class: output gap (fatal error block)

**What diverged.** The role's `Add cron entries` task (`ansible.builtin.cron`
over `with_items: mariadb_backup_list`, `no_log: true`) hit a host with no
`crontab` binary. Real prints the `[ERROR] Task failed:` / `Origin:` block
naming `get_bin_path`'s miss above the censored per-item line; krikri printed
only the censored line, so the operator lost the only explanation of the
failure. Cold and warm both diverged at the same block (605 bytes of real
output against krikri's 263).

**Why.** Two causes, both fixed on this branch:

1. `Krikri::ResultDisplay`'s no_log path suppresses ansible's uncensored
   `[ERROR]` block unless the message is one ansible composes itself (issue
   #271, and the debconf entry for #578). cron.py's CronTab resolves `crontab`
   with `get_bin_path(required=True)` before any read or write, and that
   wording names only the binary and the target's PATH entries, so the gate now
   allows it for `cron`.
2. The searched list after `in paths:` is the MODULE process's PATH, and a
   task's `environment:` replaces it there. krikri quoted its own PATH instead,
   so a case whose trigger is a PATH override could never match real.

**Fixture.** The role's cron task copied verbatim, adapted to localhost: the
role's defaults are inlined, its apt/copy/template tasks (which never reach the
cron task) are dropped, gathering is off, and the task carries an
`environment:` PATH pointing at a directory with no `crontab` in it. Real's
`get_bin_path` lists a PATH entry whether or not it exists, so the recording
does not depend on the replay host's packages; the sbin dirs real appends are
the standard ones.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
