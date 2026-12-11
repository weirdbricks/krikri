# #2636 - kpg zypper_repository: the module was never run at all

- Issue: https://github.com/weirdbricks/krikri/issues/2636
- Rows: `kpg___1795419334` (`state:558ffe8e7e60`, issue #1710) and its
  `-check` sibling (`check-mode:602327d1b8c4`, issue #1717)
- Class: behaviour / structured output - real ansible RUNS
  `community.general.zypper_repository`, krikri took the
  unavailable-module skip

**What the rows actually said.** `triage_group` files both rows as
`klass=kpg:zypper_repository` with `roles=zypper_repository` - and unlike
#2655/#2651, where the row's `module` column was only the playbook's LEAD
module and the real diff belonged to another task, here the module that
differs IS the module the playbook is about: `state:`/`check-mode:` are the
kpg oracles' state and check-mode comparisons, and the task is
`community.general.zypper_repository` itself.

**What diverged on current main** (0.9.3647, ansible-core 2.21.6, this box has
no `zypper`, `localhost` + `ansible_connection=local`):

```
- hosts: localhost
  gather_facts: false
  tasks:
    - name: state present without repo
      community.general.zypper_repository:
        name: yewxfu
      register: r1
      ignore_errors: true
```

real (`ansible-playbook -i inv.ini pb.yml`):

```
TASK [state present without repo] **********************************************
[ERROR]: Task failed: Module failed: Failed to find required executable "zypper" in paths: ...
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to find required executable \"zypper\" in paths: ..."}
```

krikri on main:

```
TASK [state present without repo] **********************************************
skipping: [localhost]
...
Task 'state present without repo' uses unimplemented plugin: community.general.zypper_repository
```

and under `--check`, where the visible line agrees, the registered result did
not:

```
real:   {"changed": false, "failed": false, "msg": "remote module (community.general.zypper_repository) does not support check mode", "skipped": true}
krikri: {"changed": false, "failed": false, "false_condition": "", "skip_reason": "Conditional result was False", "skipped": true}
```

**Root cause.** `community.general.zypper_repository` had no plugin and no
`data/argspecs.json` entry, so the task became the graceful unavailable-module
skip (recap `skipped=1`, exit 4). Real executes the module in both modes:

- `--check`: `AnsibleModule(supports_check_mode=False)`'s gate in
  `basic.py` (after argument-spec validation) answers
  `exit_json(skipped=True, msg="remote module (<name>) does not support check mode")`;
- every other run: `main()`'s first statement is
  `get_zypper_version(module)`, whose `module.get_bin_path("zypper",
  required=True)` fails on a host without zypper and drops the host - before
  even the module's own `state=present requires repo` check;
- with a zypper present the module goes on to drive `zypper addrepo`/
  `removerepo`/`refresh` and to parse `.repo` files, so a probe-only port
  would have reported a plain ok for real work.

**Fixture.** The task arguments and task names are the kpg-playbook
generator's zypper_repository shapes (`--modules zypper_repository
--chaos-percentage 40`, which is what the round's rotation produced); the
generator's `delegate_to`/`delegate_facts`/`when`/handler scaffolding is
dropped because it names hosts and vars only that round's fixtures had, and the
case runs on localhost. None of the tasks reaches a zypper binary: the first is
stopped by the probe, the rest by AnsibleModule's argument-spec validation
(which is why `data/argspecs.json` needed the module's spec entry too - the
same gap issue #2641 fixed for snap).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Fix.** `plugins/zypper_repository.cr` (the whole module, transcribed from
community.general 12.5.0), its `data/argspecs.json` entry, and the
`community.general.zypper_repository` registration in
`src/krikri/module_registry.cr`.
