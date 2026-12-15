# #2885 - frack113.ludus_ghosts_server: a denied pull reported changed

- Issue: https://github.com/weirdbricks/krikri/issues/2885
- Role: `frack113.ludus_ghosts_server` (ubuntu), round round29955168
- Class: output gap - the failure's `changed` key (and the recap's
  `changed=` counter) differed.

## What diverged

`roles/frack113.ludus_ghosts_server/tasks/1-prepare-ghosts.yml:45`:

```yaml
- name: Pull images
  community.docker.docker_compose_v2_pull:
    project_src: /opt/ghosts
```

Both engines failed the task with the same `msg`, `actions`, `cmd`, `rc`
and `stderr`, but real registered `changed: false` where krikri said
`changed: true`, so the recap's `changed=` count differed too.

## Why

`community.docker`'s `has_changes` ignores pull events by STATUS alone:
inside its working-status branch it skips any event whose status is
`Pulling` when `ignore_service_pull_events` is on, never looking at the
resource type. krikri's port scoped that skip to `Service`-typed events.

On Compose >= 2.29 the module runs `--progress json`, where a pull names
its events `Image <ref>` (parsed as type `Image`), so the type-scoped skip
never fired. A successful pull still matches because it emits image-layer
`Working` events, which real counts; a pull denied by the registry fails
before any layer starts, so those image `Pulling` events are all the
stream has and provoke the whole difference.

## Case

`playbook.yml` runs the role (only its `tasks/main.yml` and the failing
task's `1-prepare-ghosts.yml`), so the Origin points into the role's own
task file as it did in the round, in normal (non-check) mode.

A pull needs a daemon, a registry and network, none of which a corpus case
may depend on, so the case ships `fake-docker`: a stand-in CLI that answers
the module's two version probes (Compose 2.30.0, the JSON-events mode the
round ran in) and replays the round's own pull stderr verbatim - eight
image `Pulling` events, the denied image's `Error`, the `Interrupted`
warnings, then exit 1. Both engines exec that same script, so the
recording and every replay agree.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
