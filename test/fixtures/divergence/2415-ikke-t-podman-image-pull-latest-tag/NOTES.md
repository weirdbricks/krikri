# #2415 - ikke_t.grafana_podman: the failed image pull names the image without its tag

- Issue: https://github.com/weirdbricks/krikri/issues/2415
- Role: `ikke_t.grafana_podman` (round `logs___1796556913/ikke_t_grafana_podman`,
  ubuntu) via its dependency `ikke_t.podman_container_systemd`, task
  `roles/ikke_t.podman_container_systemd/tasks/main.yml:112` "running single
  container, ensure we have up to date container image"
- Class: behaviour / structured output - the `[ERROR]: Task failed:` block
  names the image differently from real's

**What diverged.** Real ansible printed, for the failed pull:

```
[ERROR]: Task failed: Module failed: Failed to pull image grafana/grafana:latest
```

krikri printed the same line with the `:latest` tag missing:

```
[ERROR]: Task failed: Module failed: Failed to pull image grafana/grafana
```

**Why krikri had it wrong.** containers.podman's `podman_image` declares
`tag=dict(type="str", default="latest")`, so AnsibleModule fills the tag in
even when the task names a bare image, and `ImageManager.__init__` composes
`image_name = "{name}:{tag}"` from it (overriding with a tag/digest the name
itself carries, `parse_repository_tag`). krikri's port built the reference
from the task's params alone: no `tag` param meant no tag at all, so the
`Failed to pull image <ref>` message, the "Pulled image" action and the
`podman pull` argv all lost the `:latest` real carries.

**Fix.** `PluginHelpers::PodmanImage.split_reference` is the module's whole
name/tag resolution (the `latest` default, the name's own tag or digest
winning, `localhost:5000/foo` keeping its registry port), returning both the
repository name `absent()`'s action prints and the reference every podman
invocation and message uses; the plugin takes both from it instead of
composing them itself.

**Fixture.** The role's task is copied verbatim (only the play, the role's own
`container_run_as_user` default and the appellee's `_container_image_list` are
supplied, and `become`/`become_user` are dropped since the case runs as a
normal user on localhost). The image carries no tag - that is the trigger - and
cannot exist, so the pull fails everywhere instead of depending on a registry.
`env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's own `envcoll` tree,
which ships containers.podman 1.17.0's `podman_image` and `module_utils` - the
release `plugins/podman_image.cr` is ported from and the one every round
installs. `expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with that tree in place.
