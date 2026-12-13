# #2527 - geerlingguy.ecr_container_build: docker_image source: build rejected before the daemon

- Issue: https://github.com/weirdbricks/krikri/issues/2527
- Role: `geerlingguy.ecr_container_build` (round29949044, Rocky, `--check`)
- Class: check-mode output gap (wrong module failure message)

**What diverged.** The role's `Build image.` task is
`community.docker.docker_image` with `source: build` (a `build.path:`
context). On the round's host no docker daemon was reachable, so real
ansible failed the task in the module's client construction:

```
Error connecting: Error while fetching server API version: ('Connection aborted.', FileNotFoundError(2, 'No such file or directory'))
```

krikri answered from its own params instead, without touching the daemon:
`docker_image: only source: pull and source: local are implemented, got 'build'`.

**Why.** `source: build` was a documented krikri scope cut, rejected in
`validate_state_and_source` before any I/O, while real constructs its API
client first (GET /version) and only looks at `source:` afterwards. The
rejection therefore pre-empted the connection failure the round hit, and a
daemon-backed run could never build at all.

**Fixture.** The role installed by the round (`tasks/` and `defaults/`
verbatim), driven by its own defaults, run in `--check` mode on localhost.
`DOCKER_HOST` is pinned in the playbook to an unreachable unix socket
because the corpus harness clears the developer shell's docker selectors;
the round's host had no daemon listening either, so the module's client
construction fails identically. The build path is never read: the
connection failure comes first, exactly as in the round.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.
