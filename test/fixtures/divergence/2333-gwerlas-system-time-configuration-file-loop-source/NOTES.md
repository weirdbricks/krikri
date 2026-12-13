# 2333 - a dotted loop source into a computed role var resolved to nothing

- Issue: https://github.com/weirdbricks/krikri/issues/2333
- Role: `gwerlas.system` (ubuntu), split off issue #2324's verification round
- Task: `Time - Configuration file` (tasks/time.yml:28), which loops over
  `{{ time_backend.templates }}`

## What diverged

Real ansible prints the looped task's own item line and then the task's
skipping line:

```
TASK [gwerlas.system : Time - Configuration file] ******************************
skipping: [testhost] => (item={'src': 'systemd/timesyncd.conf', 'dest': 'systemd/timesyncd.conf'})
skipping: [testhost]
```

krikri printed only the bare `skipping: [testhost]` - the looped task ran
as if it had no loop at all.

The loop source is a dotted reference into a role var that is itself computed
from two more role vars (`vars/main.yml`):

```yaml
time_backend_name: "{{ system_time_backend | default(default_time_backend_name | default('')) }}"
time_backend: "{{ time_backends[time_backend_name] }}"
time_backends: "{{ default_time_backends }}"
```

This engine's loop-source fast path (`resolve_template_value`) walks a
dotted reference against the runtime vars hash. `time_backend` is not in
that hash as a structure - it is a lazily-computed role var, rendered only
when something reads it - so the walk came back nil and the source was
reported as an undefined loop source. `resolve_loop_items_or_raise` swallows
an undefined loop source when the task's own `when:` is cleanly False (which
is exactly Ansible's behaviour: with `when: system_time_servers | length > 0`
false, real never iterates), so the task collapsed to one bare skipping
line - and the `(item=...)` line real prints alongside it disappeared.

## What this case pins

The `Time` block and its `Configuration file` task verbatim from
tasks/time.yml (comments and `notify:` included), over the role's
time-backend vars chain verbatim from vars/main.yml. Two values are pinned so
the case needs no fact gathering: `system_manage_time` (the role's own
`{{ not in_container }}` flag in defaults/main/feature-flipping.yml:6) at
`true`, and `system_time_backend` at `systemd-timesyncd` (the backend the
role's facts step autodetects on Ubuntu) in the play's own vars.

The trailing `debug: var=time_backend.templates` prints the source the loop
reads, so a future regression that resolves the source to something else
still trips the transcript comparison even if the skipping lines survive.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
