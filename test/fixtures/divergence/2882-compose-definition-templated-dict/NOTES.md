# #2882 - a templated mapping arg's leaves are rendered one by one

- Issue: https://github.com/weirdbricks/krikri/issues/2882
- Module: `community.docker.docker_compose_v2` (community.docker 5.2.1)
- Class: output gap (wrong failure message / task never reaches the module)

**What diverged.** `ageres210784.ansible_gitlab`'s "Start docker gitlab
container" task passes a `definition:` mapping whose nested
`environment.GITLAB_OMNIBUS_CONFIG` leaf resolves to a multi-line string.
Real ansible templates a mapping argument VALUE BY VALUE, so the module
received a real dict and failed on the host's missing docker CLI
("Cannot find docker CLI in path..."). krikri flat-templated the mapping's
whole JSON wire text, pasted the multi-line leaf in unescaped, and the
plugin saw an undecodable str: "argument 'definition' is of type str and we
were unable to convert to dict: unable to evaluate string as dictionary".

**Why.** Any template leaf whose rendered text carries a `"` or a newline
broke the JSON the strings-only param wire encodes a container as. The same
shape hits every module with a mapping (or dict-member list) argument -
`community.docker.docker_volume`+`labels:` reproduces it in one task, which
is what the integration test
(`test/integration/container_param_leaf_templating_test.cr`) pins.

**Fixture.** The role's two tasks are verbatim except `gitlab_home` (a
scratch path) and an added `docker_cli: /bin/true` - the round's host had no
docker CLI at all, and a `docker_cli` whose JSON version output is empty
makes the module's first post-argspec probe fail identically on every host,
so the transcript proves the dict was ACCEPTED. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6.
