# #2184 - docker_container: a restarting container reported changed in check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2184
- Role: `collivier.xtesting`, task `Start Jenkins` (round `logs___1796140252`)
- Class: behaviour gap (check mode: `changed` where real reports `ok`)

**What diverged.** In the round's `--check` run the task that manages the
Jenkins container was `ok` under `ansible-playbook` and `changed` under
`krikri-playbook`, so krikri also notified and ran the `Wait Jenkins`
handler and every later task header shifted by one block. The container
is crash-looping on every host (that image's `globalMatrix` CasC config
ships without the matrix-auth plugin, krikri#2164): Docker lists it with
State `restarting` while its `restart_policy: always` backoff runs, and
Docker keeps `State.Running` true the whole time.

**Why.** Real decides "already started" from the inspect payload's
`State.Running` (`is_container_running` in community.docker's
`_module_container/docker_api.py`), so a restarting container is running
and nothing needs to change. krikri compared the container-list `State`
string against `"running"`, saw `restarting`, and its check-mode start
path answered "Container jenkins would be started" (changed) without ever
asking Docker. Outside check mode the same path calls start, gets Docker's
304 for a restarting container, and reports ok - which is why only the
check-mode run diverged.

**Fixture.** The role's `Start Jenkins` task with its defaults inlined and
`docker_host` pointed at `fake-docker-api.py`, a stdlib Docker-API stub
this case ships beside its playbook: it reports exactly what Docker
reports for that container (`State` "restarting" in the list,
`State.Running` true in inspect, 304 from start). A real daemon cannot be
part of a corpus case, and podman cannot stand in for this one - it has no
restarting state, so a podman-backed repro makes both engines report
changed. `check_mode: true` on the task reproduces the round's `--check`
(per task, so the stub's own task can really run); the daemon-dependent
parameters (`published_ports`, `volumes`) are left out because comparing
them equal needs a real daemon's own normalization.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.
