# 2095 - pip does not reproduce Ansible's missing-`packaging` import gate

- Issue: https://github.com/weirdbricks/krikri/issues/2095
- Role: stackhpc.os-openstackclient (rocky), round round29933991,
  `tasks/main.yml` "Ensure required Python packages are installed"
- Evidence: `logs___1796038575/stackhpc_os-openstackclient/compare_cold.diff`

## What diverged

`ansible.builtin.pip` does `from packaging.requirements import Requirement` at
module scope and falls back to `from pkg_resources import Requirement`
(setuptools); when both imports fail it calls
`module.fail_json(msg=missing_required_lib("packaging"), exception=PACKAGING_IMP_ERR)`
before `main()` reads a single parameter (`ansible/modules/pip.py`). The
round's host had an interpreter that ran pip but could import neither, so real
ansible failed the task (`failed=1`, exit 2) while krikri's native pip plugin -
which needs neither library - carried on and installed
`python-openstackclient` (`changed`, exit 0).

krikri's pip plugin now probes the task's own interpreter (the
`ansible_python_interpreter` pin, else discovery) with pip.py's own imports
and fails with Ansible's exact `missing_required_lib` wording when both fail,
passing the packaging import's error text as the exception detail (real
reports the FIRST import's error). The from-imports rather than bare module
imports matter: on the round's Rocky 9 host pip's own upgrade of setuptools
removed the distro copy's files but left an empty `pkg_resources` directory in
site-packages, so a bare `import pkg_resources` succeeded as a namespace
package while real's from-import raised. The unit spec
(`test/unit/pip_packaging_gate_test.cr`) pins that shape directly.

## Case

The role's own pip task, with the role's defaults inlined. The round's host
interpreter cannot be committed, so the play first builds a venv without pip
(`python3 -m venv --without-pip`, which has no `packaging` and no
`pkg_resources`) and runs the divergent task under it through a task-level
`ansible_python_interpreter`. Both engines report the same
`<WORK>/venv/bin/python` in the message.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
