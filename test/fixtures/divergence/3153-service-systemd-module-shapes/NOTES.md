# Issue #3153: service action dispatched to the systemd module

https://github.com/weirdbricks/krikri/issues/3153

Audit of `ansible.builtin.service` against ansible-core 2.21.6. On a
systemd host the service action plugin dispatches to the systemd module
and only strips UNUSED_PARAMS, so the module's own argument spec and
behavior rule:

- `name` is optional (name-only task queries status; `{}` succeeds with
  `name: null, status: {}`; an empty `name` skips the unit block);
- `name`'s `service`/`unit` aliases resolve and warn when both spellings
  are set;
- `enabled: null` skips the enable branch;
- a `systemctl show` without `ActiveState` fails "Service is in unknown
  state" with the parsed `status` dict attached;
- `LoadError` fails "Error loading unit file '<unit>': ...";
- `daemon_reexec: true` runs `systemctl daemon-reexec` and reports its
  failure;
- `masked:` / `enabled:` / `state:` result fields and check-mode
  decisions;
- the `args` alias is stripped with the `Ignoring "args" as it is not
  used in "systemd"` warning, and glob characters are rejected before
  any systemctl call.

The `bin/systemctl` stand-in keys its answers on the unit name so the
case never touches the host's services.
