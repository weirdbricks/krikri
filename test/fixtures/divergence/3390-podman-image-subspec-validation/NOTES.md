# #3390 - podman_image: build/push_args suboptions were never validated, and the inspect failure doubled the wrong list

- Issue: https://github.com/weirdbricks/krikri/issues/3390 (code-quality audit of `plugins/podman_image.cr`)
- Module: `containers.podman.podman_image` (pinned release 1.17.0)
- Class: behaviour - argument-spec failures and one module-body failure message

**What the audit found.** `validate_types` carried a comment saying
build/push_args' "own suboption bool/choices surfaces are not modelled -
they only decide podman flags". They do not only decide flags: real's
`_validate_sub_spec` rejects them in the argument spec, before the
podman probe, so a task with `build: {format: banana}` visibly diverged
(`--format banana` reached podman here, a failure there). Same for
`build.cache`/`force_rm`/`rm`, `push_args.compress`/`remove_signatures`
(non-bool), `build.annotation` (non-dict), `push_args.format` and
`push_args.transport` (bad choices). The check order is real's:
top-level types/choices and required_together first, then the sub-spec
(types in declaration order, then choices), unsupported keys last.

Also `inspect_image`'s failure repeated the executable-inclusive command
list twice; real's `run_podman_command` prints `{command}` then `{args}`
(argv only), so the second list here carried a spurious executable.

**Fixture.** `executable:` points at this directory's stub, whose
`inspect` always fails, pinning the doubled-list wording; the remaining
tasks die in validation and register their `msg`es for the final debug.
`expected.out` was captured from real ansible-core 2.21.6 with the
case's envcoll (containers.podman 1.17.0) in place.
