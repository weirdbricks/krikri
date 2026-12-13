# #2620 - the Compose minimum-version gate named a bare `docker`, not the CLI the task resolved

- Issue: https://github.com/weirdbricks/krikri/issues/2620
- Class: `Module failed` wording - which CLI the failure message quotes.

## What diverged

A compose task whose `docker_cli:` names a CLI whose compose plugin is older
than 2.18.0:

```
real:   Docker CLI <docker_cli path> has the compose plugin with version 2.17.0; need version 2.18.0 or later
krikri: Docker CLI docker has the compose plugin with version 2.17.0; need version 2.18.0 or later
```

## Why

`BaseComposeManager` builds that message from `self.client.get_cli()`, i.e.
the resolved CLI - the `docker_cli:` param when the task set one. krikri's
`compose_v2_base.cr` had a `base_cli` helper hardcoded to `"docker"` (it is
the right value for the `Docker CLI docker does not have the compose plugin`
family of messages only when no `docker_cli:` was given) and used it here
verbatim; the pull-policy and `--ignore-buildable` gates in
`plugins/docker_compose_v2_pull.cr` already quoted the probed path.

## Case

`docker-stub-old` answers DockerCLIClient's `version --format '{{ json . }}'`
probe and reports 2.17.0 for `compose version --format json`, so the task
stops at the minimum-version gate - the one message that names the CLI.
`project/compose.yaml` is only there so the case would keep working if the
gate ever moved after the project checks.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
