# #3148 - full byte-to-byte comparison of containers.podman.podman_container (command, quadlet, systemd)

- Issue: https://github.com/weirdbricks/krikri/issues/3148
- Module: `containers.podman.podman_container` (pinned release 1.17.0)
- Class: structured output - `podman_actions`, `podman_quadlet`,
  `podman_systemd` and `diff` from every parameter shape and the quadlet/
  systemd writers.

**What this case pins.** The all-options check-mode task pins the
PodmanModuleParams argv order/flags for every 1.17.0 option (including
`command:` lists, dicts, aliases and list members with commas); the alias
task pins the canonical-over-alias ordering and the "Both option ... and
its alias ... are set." warnings; the secret task pins `remove_values`
censoring of the longest secret first (including `podman_quadlet`); the
quadlet tasks pin the ContainerQuadlet parameter_map order, shlex.quote
escaping, `quadlet_file_mode` mode-change diff, content-diff line arrays,
rootfs handling and idempotent second write; the systemd tasks pin
generate-systemd flags/version handling, file creation/replacement diff,
PIDFile filtering, `new: true`, error shapes and `podman_systemd`.

**Fixture.** `fake-podman` is a deterministic stateful stub; its generate
output is canned per container name (including one that echoes argv for the
options task), so no podman daemon is involved. `sysd/changeunit.service`
is the pre-existing unit file the changed-file task compares against.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with the 1.17.0 collection tree in `envcoll`.
