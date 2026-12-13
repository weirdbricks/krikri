# #2507 - docker_compose_v2_pull reports the wrong argument-spec failure

- Issue: https://github.com/weirdbricks/krikri/issues/2507
- Playbook: `000000-multi-docker_compose_v2_pull-chaos` (kpg), run in `--check`
- Class: module argument-spec validation order.

## What diverged

The chaos task hands the module a `docker_host:` AND a `cli_context:`
(plus a typo'd `tls_hsotname:`, a `client_key:` with no `client_cert:` and a
`docker_cli:` that does not exist). Real ansible fails the task at the first
argument-spec check, reporting

    parameters are mutually exclusive: docker_host|cli_context

while krikri reported

    one of the following is required: definition, project_src

- a different message, a different recap counter line and a different
recap `msg`, all from the same task.

## Why

`community.docker`'s `_common_cli.py` prepends `("docker_host",
"cli_context")` to EVERY CLI-client module's `mutually_exclusive` list,
ahead of the module's own groups (`_compose_v2.py` adds `(definition,
project_src)` and `(definition, files)`), and `_util.py`'s
`DOCKER_REQUIRED_TOGETHER` makes the cert/key pair all-or-nothing. Ansible's
check order is mutually_exclusive, then types/choices, then
required_together, then required_one_of/required_by, so the docker pair wins.

`plugins/docker_compose_v2.cr` and `plugins/docker_compose_v2_pull.cr`
share `plugin_helpers/compose_v2_base.cr`, whose validation knew only the two
`definition` groups and checked `required_one_of` straight after the choices
pass - so `docker_host|cli_context` was never looked at and the missing
`definition`/`project_src` pair was reported instead. The same pair was
hand-rolled in `plugins/docker_image_build.cr`, and the cert/key alias logic
in five other docker plugins, each with its own copy.

## Case

`playbook.yml` is the chaos playbook's failing task, verbatim except that it
runs against `localhost` instead of `delegate_to:`; `flags.txt` carries
`--check` as the round did. No docker daemon or CLI is needed: real and
krikri both fail at argument validation, before the module execs anything.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
