# 2676-docker-cli-context-env-fallback

Issue: cli_context alone accepted where ansible rejects docker_host|cli_context.

Root cause (verified vs ansible-core 2.21.6 + community.docker 5.4.0):
the CLI-client `docker_host` spec has an `env_fallback` on `DOCKER_HOST`
and no default. `ArgumentSpecValidator.validate` runs `set_fallbacks`
and `_handle_aliases` before `check_mutually_exclusive`, but
`_set_defaults` only after it, and `count_terms` intersects group
names with parameter keys (values, explicit nulls included, never
matter). So `cli_context:` fails the pair when DOCKER_HOST reaches
the module environment - via task `environment:` or the controller
env - or when `docker_host:`/`docker_url:` is given at all, null
included; with no DOCKER_HOST anywhere it passes validation (then
fails later on project/daemon). Krikri counted only given param
values, so all of those ran the task.

Also verified: spec defaults do NOT count (git `bare` default beside
`separate_git_dir:`, debug `var:` beside `msg` default both pass in
real), so the "default counts unless unset" framing in the issue was
corrected against live behaviour; the fix models aliases+fallback
before the check, defaults after.
