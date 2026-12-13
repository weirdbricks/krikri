# #2159 - deploy_helper's unsupported-parameters error names the resolved FQCN, not the task's spelling

- Issue: https://github.com/weirdbricks/krikri/issues/2159
- Playbook: krikri-playbook-generator `000001-multi-cronvar-chaos.yml`
  ("Deploy_helper #1.1"), kpg class `deploy_helper: chaos` (`Jinja on
  t1:owner`, `Typo on t1:shared_path`, `WrongType on t1:unfinished_filename`)
- Class: output text - the task fails on both engines, with a different name
  in the message

**What diverged.** The generated task invokes the module by FQCN
(`community.general.deploy_helper:`) and carries the typo'd key
`shraed_path`. Real ansible prints

```
[ERROR]: Task failed: Module failed: Unsupported parameters for (community.general.deploy_helper) module: shraed_path. ...
```

while krikri printed

```
[ERROR]: Task failed: Module failed: Unsupported parameters for (deploy_helper) module: shraed_path. ...
```

Both engines' `fatal:` line repeated that name, so the whole failure result
differed.

**Why krikri had it wrong.** Real's `AnsibleModule` names itself after the
name the task wrote: the action layer passes
`"_ansible_module_name = self._task.action"` (`plugins/action/__init__.py`)
when no action plugin requests a module itself, and `basic.py` promotes it
into `self._name`, which the `Unsupported parameters for (%s)` message
prints - see `module_utils/basic.py`'s `_check_arguments`. `self._task.action`
is the SOURCE spelling, so an FQCN task prints the FQCN and a
`collections:`-scoped bare `deploy_helper:` task prints the bare name
(live-verified vs ansible-core 2.21.6 with both spellings).
`plugins/deploy_helper.cr` hardcoded the bare name, and the engine's
`_module_name` param could not fix it: dispatch stores the RESOLVED name
there, which is the FQCN for both spellings.

**Fix.** The executor now also hands the plugin the as-written action
spelling, `_ansible_action_name` (`task.action_name || task.module_name`),
next to `_module_name`, and `plugins/deploy_helper.cr` prints it in the
unsupported-parameters message.

**Fixture.** The failing task is copied verbatim, with only what localhost
requires: `delegate_to: '{{ kpg_delegate }}'`/`delegate_facts:` dropped, and
the fixture hosts' group vars for `kpg_group`/`kpg_owner` plus the previous
task's register supplied as play vars so the module is reached instead of
failing on an undefined variable. The module never touches the filesystem:
the argspec check rejects `shraed_path` before the module body runs.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general.
