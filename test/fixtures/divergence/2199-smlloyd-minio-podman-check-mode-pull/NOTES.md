# #2199 - podman_image pulled for real under `--check`

- Issue: https://github.com/weirdbricks/krikri/issues/2199
- Role: `smlloyd.minio_podman` (round29936389, rocky), check phase, task
  `tasks/main.yml` "Pull minio image"
- Class: check-mode behaviour - exit code and task result differ: real
  reports the would-be pull as `changed`, krikri ran the pull for real and
  failed the play

**What diverged.** Under `--check` real printed

```
TASK [smlloyd.minio_podman : Pull minio image] *********************************
changed: [testhost]
```

while krikri (already resolving the bare `podman_image:`, issue #2197)
actually executed `podman pull` and stopped the play on its failure:

```
TASK [Pull minio image] ********************************************************
[ERROR]: Task failed: Module failed: Failed to pull image docker.io/minio/minio:krikri-2199-no-such-tag
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to pull image ..."}
```

Exit code 2 against real's 0, and every following task differs because the
play ended early (the round's recap read `changed=1` against real's
`changed=4`).

**Why krikri had it wrong.** `plugins/podman_image.cr` ignored
`_ansible_check_mode`: it ran `podman pull` / `podman rmi -f` in check mode
like any other run. containers.podman 1.17.0's `podman_image.py` declares
`supports_check_mode=True` and gates every mutating podman call on
`not module.check_mode`, after it has already recorded the action and set
`changed: true`.

**Fix.** `plugins/podman_image.cr` reads `_ansible_check_mode`:

- present(): the pull is skipped, the "Pulled image <ref>" action is
  recorded and `changed` is forced true (real never compares image IDs in
  check mode). The `image` key keeps the module's initial empty dict when
  the image is still absent, because real's `find_image()` finds nothing
  and its `if image and not results["image"]` never assigns it - captured
  at `-v`: `"image": {}`.
- absent(): the `rmi` is skipped and the removal is still reported
  (`changed: true`, `"image": {"state": "Deleted"}`, action "Removed image
  <name>").

**Fixture.** The role's task is copied verbatim (only the play's
`hosts`/`vars` are added, supplying the role's own defaults), `flags.txt`
runs both engines with `--check`, and the tag is `krikri-2199-no-such-tag`
so a krikri that still pulls fails instead of silently succeeding. Real
never touches the registry in check mode, so the expected transcript does
not depend on the network; the `podman image exists` probe still needs the
target's podman binary, exactly like the #2197 case.

`env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's own `envcoll`
tree, which ships containers.podman **1.17.0**'s `podman_image` module and
its `module_utils` - the release this port's check-mode behaviour was
verified against and the one every round installs. krikri ignores the path:
its own baked tables are the 1.17.0 snapshot. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6 with that tree
in place.
