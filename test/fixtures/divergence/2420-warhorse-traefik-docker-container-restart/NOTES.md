# #2420 - cold:warhorse.traefik_docker: output differs between ansible-playbook and krikri-playbook

- Issue: https://github.com/weirdbricks/krikri/issues/2420
- Role: `warhorse.traefik_docker`, round round29942843 (`logs___1796565585`)
- Class: behavioural bug (`RUNNING HANDLER [warhorse.traefik_docker : restart traefik container]`)

**What diverged.** The role's `setup : create traefik configuration` copy
notifies `restart traefik container`, whose whole body is
`community.docker.docker_container: name: "{{ traefik_container_name }}"` +
`restart: true`. ansible-core 2.21.6 + community.docker 5.2.1 reports
`changed` there (its `present()` reaches the
`elif state in ("started", "healthy") and self.param_restart` branch for a
matching RUNNING container, and `container_restart` unconditionally sets
`results["changed"] = True` - restart is the one documented non-idempotent
option), so the recap read `changed=12` on the cold run. krikri did not
implement the `restart:` option at all: it silently ignored it, left the
container alone and reported `ok`, so the recap read `changed=11`.

**Fixture.** The role's handler is copied verbatim, with the role's own
default `traefik_container_name: 'traefik'` inlined in place of the `{{ }}`
variable and `docker_host:` pointed at the Docker-API stub beside this
playbook. The role's apt/docker prep tasks are left out: they need a real
host, and none of them decides the question this case pins (the stub already
reports the running container they would have left behind).

The stub is the same shape as
`2184-docker-container-restarting-check-mode`'s: it answers the endpoints
`docker_container` reads for a `state: started` match, plus the restart
itself (real posts `/containers/<id>/restart`; krikri reaches the same end
state through `/containers/<id>/stop` + `/start`, which the stub accepts
too), so the case replays in-process without a Docker daemon.
