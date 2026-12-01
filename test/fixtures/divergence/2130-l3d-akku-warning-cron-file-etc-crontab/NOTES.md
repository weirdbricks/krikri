# 2130 - l3d.akku_warning: cron refuses to manage /etc/crontab

- Issue: https://github.com/weirdbricks/krikri/issues/2130
- Role: `l3d.akku_warning` (ubuntu), round `logs___1796086053/l3d_akku_warning`

## What diverged

The role's `Check akku every 3 minutes` task passes

```yaml
cron:
  name: check if akku still okay
  job: /opt/akku.sh
  minute: '*/3'
  user: '{{ akku_user }}'
  cron_file: /etc/crontab
```

ansible-playbook fails there:

```
[ERROR]: Task failed: Module failed: Will not manage /etc/crontab via cron_file, see documentation.
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Will not manage /etc/crontab via cron_file, see documentation."}
```

krikri reported `changed` (running as root it actually rewrote
`/etc/crontab`), so the play recap and the exit code differed too
(ansible 2, krikri 0 cold and warm).

`cron.py main()` rejects the literal `/etc/crontab` as the first thing it
does with `cron_file`, before it builds `CronTab` (and so before it resolves
the `crontab` binary or runs its own option checks). krikri had no such
guard: it resolved the path and wrote it like any `/etc/cron.d` file, which
is wrong because `/etc/crontab`'s lines carry an extra user column that this
module's writer would drop.

The fix is the same guard in `plugins/cron.cr`, placed at the same point in
the ordering (after the argument-spec checks, before the crontab-binary
lookup).

## Case

`playbook.yml` runs the role's task, with the role's `defaults/main.yml`
`akku_user` line so the rendered `user:` matches. Two adaptations are
documented in the playbook itself: `become: yes` is dropped (the module
refuses the path before it touches the host, and the corpus never runs as
root), and gathering facts is kept because `akku_user` reads
`ansible_user_id`.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
