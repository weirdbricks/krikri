# #2197 - bare `podman_image:` dropped as an unimplemented plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2197
- Role: `smlloyd.minio_podman` (round29936389, rocky), task
  `tasks/main.yml` "Pull minio image"
- Class: behaviour - exit code and play length differ: real fails the play
  at the pull, krikri skipped the task and ran on

**What diverged.** The role writes the bare short name:

```yaml
- name: Pull minio image
  podman_image:
    name: '{{ minio_podman_image_name }}'
    tag: '{{ minio_podman_image_tag }}'
    force: '{{ minio_podman_force_pull }}'
```

Real ansible resolved it to `containers.podman.podman_image` (the round
installs that collection beside `site.yml`), ran the module and stopped the
play at its pull failure:

```
[ERROR]: Task failed: Module failed: Failed to pull image docker.io/minio/minio:latest
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Failed to pull image docker.io/minio/minio:latest"}
```

krikri printed `skipping: [testhost]` plus a trailing
`Task 'Pull minio image' uses unimplemented plugin: podman_image`, then went
on to the role's `when: image_pulled.changed` "delete old container" task
(also skipped, since the register never happened) and its following tasks -
so the block count, the recap counters and the exit code all differed.

**Why krikri had it wrong.** `plugins/podman_image.cr` exists and
`containers.podman.podman_image` is registered in `AVAILABLE_PLUGINS`, but
`MODULE_SEARCH_COLLECTIONS` - the table a bare name is qualified through -
had no `containers.podman` entry, so `resolve_module_name` never tried
`containers.podman.podman_image` and the task kept the unresolved bare name.

**Fix.**

- `src/krikri/module_registry.cr`: `containers.podman` joins
  `MODULE_SEARCH_COLLECTIONS`, so the collection's bare names resolve like
  `community.crypto`'s already do.
- `plugins/podman_image.cr`: a failed pull now returns the pinned 1.17.0
  release's `fail_json(msg="Failed to pull image {image_name}")` result
  verbatim - podman's stderr is not glued onto the message and no
  stderr/stdout key is added. krikri previously appended the podman output
  (`Failed to pull image ...: Trying to pull ... / Error: ...`), which the
  round's transcript shows real never prints.

**Fixture.** The role's task is copied verbatim (only the play's
`hosts`/`vars` are added, supplying the role's own defaults); the tag is
`krikri-2197-no-such-tag` instead of `latest`, so the pull fails everywhere -
including where `minio/minio:latest` is reachable and pulled successfully -
and the transcript never depends on the registry's own stderr, which the
pinned module discards.

`env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's own `envcoll`
tree, which ships containers.podman **1.17.0**'s `podman_image` module and
its `module_utils` - the release `plugins/podman_image.cr`'s argument spec,
result shape and modelled `to_native` deprecation are ported from, and the
one every round installs. Both the capture and the replay therefore resolve
the bare name, import and deprecation exactly as the round's controller did.
The collections bundled with the ansible package (1.21.2) would instead
word the failed pull with extra `stdout`/`stderr` keys and print no
deprecation, pinning a release this port does not target. krikri ignores
the path: its own baked tables are the 1.17.0 snapshot. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6 with
that tree in place.
