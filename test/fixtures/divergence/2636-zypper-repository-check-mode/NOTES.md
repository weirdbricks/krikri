# #2636 - kpg zypper_repository under --check: the module's own skip

- Issue: https://github.com/weirdbricks/krikri/issues/2636
- Row: `kpg___1795419334`'s `-check` sibling (`check-mode:602327d1b8c4`,
  issue #1717); the same run's `state:558ffe8e7e60` row is
  `2636-zypper-repository-probe`
- Class: behaviour / structured output - a check-mode skip whose result
  krikri could not produce

**What diverged on current main.** `community.general.zypper_repository`
declares `supports_check_mode=False`, so real's `AnsibleModule` gate
(`basic.py`, after argument-spec validation) answers
`exit_json(skipped=True, msg="remote module (<name>) does not support check
mode")`. The visible `skipping: [localhost]` line already matched krikri's
unavailable-module skip, but the registered result did not:

```
real:   {"changed": false, "failed": false, "msg": "remote module (community.general.zypper_repository) does not support check mode", "skipped": true}
krikri: {"changed": false, "failed": false, "false_condition": "", "skip_reason": "Conditional result was False", "skipped": true}
```

Argument-spec validation still runs first under `--check`, which the second
task pins: a typo'd option (`auto_ipmort_keys`) fails exactly as it does on a
normal run (that half needs the module's `data/argspecs.json` entry - the same
gap issue #2641 fixed for snap).

**Fixture.** Task arguments and task names are the kpg-playbook generator's
zypper_repository shapes; the generator's `delegate_to`/`delegate_facts`/
`when`/handler scaffolding is dropped and the case runs on localhost with
`--check` in `flags.txt`. No zypper binary is involved: the skip happens before
the module's `get_zypper_version` probe.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
