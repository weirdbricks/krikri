# #3230 - environment: post-validation precedes args and the later Task keywords

- Issue: https://github.com/weirdbricks/krikri/issues/3230
- Role: AdopteUnOps.rancher-scale-service (task `Scaling service {{ service_fqdn }}`)
- Class: output gap (keyword-failure precedence)

**What diverged.** Real post-validates the task's keywords in ansible's
fattributes order, where `environment:` sits ahead of the later Task
attributes (`run_once`, `ignore_errors`, `any_errors_fatal`, `timeout`,
`debugger`) and ahead of module-arg finalization. The role's environment
carries an undefined `rancher_api_key` while the task name and shell args
also name an undefined `service_fqdn`; real fails on `environment:` first,
krikri failed on `_raw_params` first.

**Why.** krikri resolved `environment:` only after substituting the module
args (and after the later Task keyword probes). The executor now validates
environment between the early PlayContext/PlayContext-populated probes and
the remaining Task keywords/args, through the shared keyword-error wording
and chain builders.

**Fixture.** The role's failing task, adapted only to run against localhost;
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
