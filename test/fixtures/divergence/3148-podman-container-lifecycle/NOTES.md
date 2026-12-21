# #3148 - full byte-to-byte comparison of containers.podman.podman_container

- Issue: https://github.com/weirdbricks/krikri/issues/3148
- Module: `containers.podman.podman_container` (pinned release 1.17.0)
- Class: behaviour / structured output - the plugin only validated arguments
  and probed the podman executable; every state's real work was unported, so
  on a host with podman (or a stub) krikri reported `ok` where real created,
  started, stopped, recreated or removed the container and reported its
  `actions`/`podman_actions`/`container`/`stdout`/`stderr` result keys.

**What the audit found and fixed.** `plugins/podman_container.cr` now ports
containers.podman 1.17.0's `podman_container.py` +
`module_utils/podman/podman_container_lib.py`: the full argument spec (all
143 options, aliases, defaults, type conversion, log_opt suboption pass,
choices including list choices and the bare suboption-dict error, aliases
warnings, unsupported-parameter wording), `main()`'s present/created image
check, `get_bin_path` probe, image exists/pull (with tls_verify/authfile/
arch/decryption_key/platform/os/variant flags and pull failures), the
PodmanModuleParams argv builder for create/run/start/stop/delete/restart,
the PodmanContainerDiff idempotency comparison and `--diff` payload, the
`PodmanContainer` state machine (absent/present/started/stopped/created/
quadlet, force_restart, recreate, no-image branches, check mode), the
`generate_systemd`/`delete_systemd` file handling, the ContainerQuadlet
writer and `remove_values` secrets censoring. Result key order and failure
shapes (module `fail_json`, uncaught Python JSONDecodeError/TypeError
crashes) match real 2.21.6. `src/krikri/plugin_helpers/podman_container.cr`
holds the pure argv/diff/quadlet/Python-formatting logic; the parser keeps
list/raw `command:` arguments in their native JSON list shape for this
module, and the controller-side argspec validator now uses the list-choices
wording for marked native list values and the alias-warning order for tasks
that spell two aliases of one option.

**Fixture.** A stateful `fake-podman` stub keeps container state inside the
scratch tree, so the whole state machine and idempotency run without any
container daemon or host container. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 with the 1.17.0
collection tree in `envcoll` (the bundled 1.21.2 tree has a different
module_utils/argument_spec), so the transcript is machine-independent.
