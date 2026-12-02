# Rheinwerk.update_sshd_config: Validating arguments against arg spec 'main' - Configure sshd with a key revocation list and authorized principals files

- issue: #2202
- role: Rheinwerk.update_sshd_config
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796193418/Rheinwerk_update_sshd_config
- phase: cold and warm (block 4)
- task: Validating arguments against arg spec 'main' - Configure sshd with a key revocation list and authorized principals files
- round versions: krikri 0.9.3370 (debug), ansible-playbook [core 2.21.6]

## Divergence

The role's defaults name the consumer's `CD_ENV` contract one level down, inside
`_sshd_krl` (`s3_key`), and `CD_ENV` is undefined for this round. Real ansible
templates every spec option it collected out of task_vars as ONE dict
(`ActionModule.get_args_from_task_vars` ->
`self._templar.template(args)`), and the templar recurses, so the nested
`s3_key` default fails the validation task itself.

krikri rendered only the option's TOP-LEVEL value, so `_sshd_krl` (a dict) went
through validation untouched: the validation task reported `ok`, the role's
three asserts passed, and the same undefined name only surfaced two tasks later
inside the principals loop.

    ansible: ok=1  failed=1  (validation task failed)
    krikri:  ok=5  failed=1  (block task failed, Origin tasks/main.yml:10:7)

The fix makes `execute_validate_argument_spec` render a provided option's value
recursively, like the templar does, and attribute the cause to the failing
nested leaf's own declaration (`defaults/main.yml:7:11` here).

## Corpus fit

`playbook.yml` is the round's entry play with only the target adapted to
localhost; `roles/` is the role tree the round ran. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6.
