# #2687 - pip: umask 0o-prefix rejected and virtualenv_command -p used a literal python3

- Issue: https://github.com/weirdbricks/krikri/issues/2687
- Found by: follow-up while fixing #2585, confirmed against ansible-core 2.21.6
  (localhost, local connection)

## What diverged

`umask: "0o22"` is accepted by pip.py because it converts the string with
`int(value, 8)`, and Python's `int(..., 8)` understands the `0o` prefix
(`int("0o22", 8) == 18`). krikri used Crystal's base-8 parser, which does
not, and failed `umask must be an octal integer`.

`setup_virtualenv` appends `-p%s` % `sys.executable` when
`virtualenv_python:` is absent and the command is not a venv/pyvenv one.
Real's recorded `cmd` is therefore
`["/usr/bin/python3", "-p/usr/bin/python3", "<venv>"]` (the module interpreter,
here the inventory's ansible_python_interpreter), where krikri hardcoded the
literal `python3` and recorded `-ppython3`.

## Case

The first task only creates a throwaway virtualenv under `<WORK>`. The second
fails before any venv exists (the non-venv command rejects `-p`) and its
`cmd` array is the observable.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2687-pip-umask-octal-and-venv-command`,
never from krikri's own output.
