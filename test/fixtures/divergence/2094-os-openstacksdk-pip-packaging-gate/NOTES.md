# #2094 - stackhpc.ansible-role-os-networks: pip module's packaging gate

- Issue: https://github.com/weirdbricks/krikri/issues/2094
- Role: `stackhpc.ansible-role-os-networks` (round round29934035, rocky,
  cold+warm), through its dependency `stackhpc.os_openstacksdk`
- Class: behavioural: Ansible failed the role's install task, krikri ran pip
  and reported pip's own downstream error (cold) or installed the package
  (warm).

**What diverged.** `stackhpc.os_openstacksdk`'s
`tasks/main.yml` installs `pip`/`setuptools` with `state: latest` and then
`openstacksdk`. Real ansible-core's `pip.py` imports
`packaging.requirements` at module level and falls back to `pkg_resources`;
when NEITHER is importable, `main()` fails the task with
`missing_required_lib("packaging")` before running pip at all. On the round's
Rocky target the first task upgraded setuptools to a release without
`pkg_resources`, so by the install task neither library was importable and
Ansible stopped the play there while krikri's native pip plugin went ahead
(cold: pip's PyYAML build failure; warm: the package installed and the play
carried on a task further than Ansible's).

The fix reproduces that import gate in krikri's `pip` plugin, before pip
discovery or any install.

**Fixture.** The role's failing task verbatim (its `os_openstacksdk_*` role
defaults inlined as play vars so it runs without the role).

`inventory.ini` pins `ansible_python_interpreter=./case-python`, a wrapper
that puts the case directory first on `PYTHONPATH`. The directory ships
`packaging/` and `pkg_resources/` stubs whose `__init__` raises exactly the
ImportError a missing library does, so the gate fires on any machine no
matter which of the two the machine really has installed. That selects the
same branch the round hit, and the message's only machine-dependent part,
the hostname, is normalized to `<HOST>` by `Krikri::DivergenceTranscript`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
