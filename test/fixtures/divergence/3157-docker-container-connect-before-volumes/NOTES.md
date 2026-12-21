# Issue #3157: docker_container connects before volume validation

https://github.com/weirdbricks/krikri/issues/3157

Triplepoint.home_assistant's set_fact concatenation leaves `volumes:` as the
string `"['/etc/home-assistant:/config', '/etc/localtime:/etc/localtime:ro'] + []"`,
which docker_container's list conversion turns into an invalid volume mode
`ro'] + []`. Real community.docker constructs its AnsibleDockerClient first,
whose GET /version fails with "Error connecting: ..." when the daemon is
unreachable, so that connection error outranks the volume-mode validation.
The case pins an unreachable DOCKER_HOST and runs the role's failing task in
check mode; expected.out is captured from real ansible-core 2.21.6.
