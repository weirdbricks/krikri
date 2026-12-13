# #2502 - frack113.ludus_ghosts_server: a compose pull the play never ran

- Issue: https://github.com/weirdbricks/krikri/issues/2502
- Role: `frack113.ludus_ghosts_server` (ubuntu), round round29947354
- Class: check-mode behaviour - the task was skipped instead of failing.

## What diverged

`roles/frack113.ludus_ghosts_server/tasks/1-prepare-ghosts.yml:45`:

```yaml
- name: Pull images
  community.docker.docker_compose_v2_pull:
    project_src: /opt/ghosts
```

`community.docker.docker_compose_v2_pull` had no krikri port, so the task
was dropped as an unimplemented plugin: krikri printed
`skipping: [testhost]` and ran on to the role's next include, where the
compose project's own `up` failed. Real ansible runs the pull, whose images
are not all reachable, so the pull itself is the fatal task.

That single skipped task is the whole diff: `fatal` vs `skipping` at block
42, a different failing task (and Origin) at block 43, `ok=21 failed=1
skipped=16` vs `ok=22 failed=1 skipped=17`, and the per-image
`[WARNING]: Docker compose: image ...: Interrupted` lines only a running
pull emits.

## Why

The module is a second Ansible module over the same
`BaseComposeManager` (`module_utils/_compose_v2.py`) as
`docker_compose_v2`: same CLI probe, same project-dir/files checks, same
stderr event parser, same `changed`/`actions`/`cmd`/`msg` result shape.
`plugins/docker_compose_v2_pull.cr` is the port - `PullManager.run`'s
`docker compose pull [--policy] [--ignore-buildable]
[--ignore-pull-failures] [--include-deps] [--dry-run] -- [services]` - and
the shared machinery moved into
`src/krikri/plugin_helpers/compose_v2_base.cr` so the two plugins cannot
drift apart.

Two details the port had to model, both live-verified against
ansible-core 2.21.6 + community.docker 5.2.1:

- in check mode the command is a `--dry-run` pull, and a service's
  `Pulling` event then counts as a change (real ignores those events
  outside check mode unless `policy=missing`), so the failing pull also
  registers `changed: true`;
- the failure `cmd` is `get_cli()` joined with the COMPOSE argv only (no
  sign of the `--host` the real exec carries, no local `cd`), and a
  status-`Warning` event (`Image x Interrupted`) becomes a
  `Docker compose: image x: Interrupted` module warning;
- on Compose >= 2.29 the argv carries `--progress json` and the events are
  JSON objects, so the port needs real's `parse_json_events`: the
  per-image `Pulling` actions, the two `Error when processing image ...:
  Error` lines and the trailing `General error:` block all come out of
  that stream, and only its `Warning` events warn. That is the shape the
  round itself hit (its hosts run 2.30).

## Case

`playbook.yml` runs the role itself (only `tasks/main.yml` and the failing
task's `1-prepare-ghosts.yml`), so the Origin points into the role's own
tasks file as it did in the round, with `flags.txt` carrying `--check`.

A pull needs a daemon, a registry and network, none of which a corpus case
may depend on, so the case ships `fake-docker`: a stand-in CLI that answers
the module's two version probes (Compose 2.30.0, the JSON-events mode the
round ran in) and replays the events of a dry-run pull whose images are
unreachable. Both engines exec that same script, so the recording and every
replay agree.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
