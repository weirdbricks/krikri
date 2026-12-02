# #2232 - andrewrothstein.docker-cleanup: the cron task name's set order

- Issue: https://github.com/weirdbricks/krikri/issues/2232
- Role: `andrewrothstein.docker-cleanup` (ubuntu host, round `logs___1796226765`)
- Class: output gap (task header text)

**What diverged.** The role's third task templates the list of docker objects it
will prune into its own `name:`:

```yaml
- name: configure docker object (:= {{ docker_cleanup_items | intersect(docker_cleanup_scoped_prune_commands.keys()) }} ) cleanup cron job
```

ansible printed `['container', 'volume', 'network', 'image']`, krikri
`['container', 'image', 'network', 'volume']` (cold and warm alike).

**Why.** `intersect` is `list(set(a) & set(b))`, so its element order is
CPython's hash-table order rather than the order either operand lists. krikri
reproduced CPython's set order for integer lists only
(`src/krikri/py_set.cr`) and fell back to first-seen order for anything else,
which for strings is the declared order. `PySet` now takes int and string
members, hashing strings with the same zeroed-secret siphash13
`src/krikri/python_set_order.cr` already reproduces for ansible's own parser
error messages, so `PySetKey = Int64 | String`.

A string hash is only reproducible when CPython's per-process secret is
pinned, and `PYTHONHASHSEED=0` (what `krikri-role-tester` exports for both
engines, and what this case's `env.txt` pins) is the only one krikri emulates.
With no pinned seed - or any other value - two runs of real ansible disagree
with each other, so krikri keeps its deterministic first-seen order there.

**Keeping the case runnable.** The role's task runs the `cron` module, which
would write the invoking user's crontab, so `flags.txt` runs the play under
`--check` (the module compares without installing) and the role's
`become: yes`/`become_user: root` are dropped - the corpus never runs as root.
