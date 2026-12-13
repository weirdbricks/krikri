# #2525 - juju4.openwebui: a failed pip install loses the virtualenv creation output

- Issue: https://github.com/weirdbricks/krikri/issues/2525
- Role: `juju4.openwebui` (ubuntu, round29949133,
  `logs___1796942628/juju4_openwebui`)
- Task: `Install openwebui pip`
- Class: output gap - the failed install's msg starts at pip's own output

## What diverged

The role installs `open-webui` into a fresh virtualenv. On the round's host the
install ran out of disk space, so both engines failed the task, but real
ansible's failure msg began with the virtualenv tool's own creation banner:

    [ERROR]: Task failed: Module failed: stdout: created virtual environment CPython3.12.3.final.0-64 in 268ms
    ...
    :stderr: ERROR: ...

krikri's began at pip's output instead (`:stderr: ERROR: ...`), because it threw
the venv-creation command's output away instead of accumulating it the way
pip.py's `main()` does (`out, err, venv_cmd = setup_virtualenv(...)` then
`out += out_pip`; `_fail` reports that pair).

## Corpus fit

The role's task is verbatim except for dropping its `become:`/`become_user:`
pair (the case runs as the invoking user on localhost) and pointing
`virtualenv_command:` at this case's `virtualenv` stub. The stub builds a real
venv with the stdlib module while printing the banner the real virtualenv tool
prints (the first line of the round's msg), and `extra_args: --no-index` makes
the install fail fast without network access. The round's disk exhaustion
cannot be reproduced locally and is not what diverged - the missing banner is,
and it reproduces on any host.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2525-juju4-openwebui-pip-venv-creation-output`,
never from krikri's own output.
