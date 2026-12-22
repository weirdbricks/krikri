# #3185 - role task name's leading space was stripped before the role prefix was added

- Issue: https://github.com/weirdbricks/krikri/issues/3185
- Role: adshares.adservice (round round29965367)
- Class: output gap - TASK banner header text.

## What diverged

`adshares.adservice` defaults `service_name` to `null`, so the role task
names template to strings beginning with a space (`" | Config service"`).
Ansible's default callback strips the COMPOSED `task.get_name()` label
(`"adshares.adservice :  | Config service"`), keeping both the role
prefix's trailing space and the name's leading space. krikri stripped the
bare task name first and only then prepended the role prefix, collapsing
the two spaces into one (`TASK [adshares.adservice : | Config service]`).

The case keeps the role's main.yaml and config.yaml verbatim, trimmed to
the included tasks that reach the failing Check CPU task.
