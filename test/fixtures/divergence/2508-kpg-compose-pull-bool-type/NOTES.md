# #2508 - kpg chaos: docker_compose_v2_pull reported the choices error, not the type error

- Issue: https://github.com/weirdbricks/krikri/issues/2508
- Playbook: `000029-multi-docker_compose_v2_pull-chaos` (`krikri-playbook-generator`,
  seed 1796915289), check mode
- Class: `Module failed` wording - the task failed on the WRONG argument

## What diverged

The task mixes three injected faults: `check_files_existing: ubwley` (a
wrong-typed bool), `policy: always_x` (not one of the allowed choices) and
two invented options (`ignore_buildable_bogus`, `lts`).

Real ansible fails on the bool:

```
argument 'check_files_existing' is of type str and we were unable to
convert to bool: The value 'ubwley' is not a valid boolean. ...
```

krikri failed on the choice instead:

```
value of policy must be one of: always, missing, got: always_x
```

## Why

`ansible-core`'s `ArgumentSpecValidator.validate` runs
`_validate_argument_types` BEFORE `_validate_argument_values` and the
module only ever surfaces `errors[0]`, so a bad type always outranks a bad
choice (the unsupported-params error is collected during the walk but
appended LAST, which is why the two invented options never show).

krikri's controller-side `ArgspecValidator` mirrors that order from
`data/argspecs.json` - but the table had no entry for
`community.docker.docker_compose_v2_pull` (the plugin landed with issue
#2502 and the table was never regenerated), so the shared validator
returned "no spec, nothing to check" and the only gate left was the
plugin's own hand-rolled pass, which checked choices and never a type.

`docker_compose_v2`, the sibling module over the same
`BaseComposeManager`, had an entry all along - which is why the play's
#29.1 task matched (mutually-exclusive error first) while #29.0 did not.

## Case

`playbook.yml` is the round's failing task with its module args copied
verbatim, pinned to localhost (`connection: local`, `inventory.ini` fixes
the interpreter so no discovery warning enters the transcript); `flags.txt`
carries `--check` as the round ran. Argument validation happens before the
module touches a daemon, a project directory or the CLI, so the case needs
no docker stub.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
