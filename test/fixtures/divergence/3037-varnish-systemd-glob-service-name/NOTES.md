# #3037 - a service task on a systemd host rejects glob characters in the unit name

- Issue: https://github.com/weirdbricks/krikri/issues/3037
- Role: `davidalger.varnish` (rocky), handler `restart varnish`
- Class: behavioural divergence (the task failed with the missing-unit
  message instead of the systemd module's glob-pattern guard)

**What the round showed.** The role's `restart varnish` handler runs
`service: {name: "{{ item }}", state: restarted}` with the loop item
`[] + [ 'varnish' ]`. Ansible's service action plugin dispatches to the
`systemd` module on a systemd host, and `systemd_service.py` rejects glob
metacharacters (`*`, `?`, `[`, in that order) in the unit name right after
argument validation, before it resolves or runs `systemctl`. Krikri's
service plugin had no such guard, so it probed `systemctl show` and failed
with `Could not find the requested service ...: host`.

**Fixture.** `playbook.yml` is the issue's failing handler task (a looped
`service:` task); `inventory.ini` pins `ansible_service_mgr=systemd` so the
action plugin takes the systemd-module path without gathering facts.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
