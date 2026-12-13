# #2685 - pip: state=latest dropped requirements:, and empty-string params bypassed Python truthiness

- Issue: https://github.com/weirdbricks/krikri/issues/2685
- Found by: follow-up while fixing #2585, confirmed against ansible-core 2.21.6
  (localhost, local connection)

## What diverged

`ansible/modules/pip.py` builds one command as `pip + state_map[state]` and
then appends `-r <file>` for `requirements:` regardless of state, so
`state: latest` with a requirements file runs `pip install -U -r <file>` and
its freeze snapshot decides changed. krikri's `latest` branch called
`install` without the requirements, which fell through to the
"name or requirements is required" failure.

The same module tests `requirements:` and `virtualenv:` with Python
truthiness. An empty `requirements: ''` is therefore absent (a newly created
virtualenv is the whole change, `changed`), and an empty `virtualenv: ''` is
falsy for venv creation but is still not `None` when `_get_pip` receives it,
so it takes the venv branch and fails `Unable to find pip in the virtualenv,
, under any of these names: pip3, pip.`

## Case

Each task's only host mutation is a throwaway virtualenv under the scratch
`<WORK>` directory (`/usr/bin/python3 -m venv`); no package is installed.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2685-pip-latest-requirements-and-empty-params`,
never from krikri's own output.
