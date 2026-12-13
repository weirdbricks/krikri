# #2170 - zypper's unsupported-parameters error names the resolved FQCN, not the task's spelling

- Issue: https://github.com/weirdbricks/krikri/issues/2170
- Playbook: krikri-playbook-generator `000028-multi-zypper-chaos.yml`
  ("Zypper #28.0"), kpg class `zypper: chaos` (`Typo on t0:oldpackage`,
  `Hallucinate on t0:skip_post_errors`,
  `ViolateConstraint on t1:required_if:command`)
- Class: output text - the task fails on both engines, with a different name
  in the message

**What diverged.** The generated task invokes the module by FQCN
(`community.general.zypper:`) and carries the typo'd/generated keys
`oldpackaeg` and `skip_post_errors_bogus`. Real ansible prints

```
[ERROR]: Task failed: Module failed: Unsupported parameters for (community.general.zypper) module: oldpackaeg, skip_post_errors_bogus. ...
```

while krikri printed

```
[ERROR]: Task failed: Module failed: Unsupported parameters for (zypper) module: oldpackaeg, skip_post_errors_bogus. ...
```

Both engines' `fatal:` line repeated that name, so the whole failure result
differed. The rest of the playbook's tasks (virt_net's `required_if:command`
failure, the delegated lookup/handler tasks) matched; this was the only
diverging line.

**Why krikri had it wrong.** Real's `AnsibleModule` names itself after the
name the task wrote: the action layer passes
`"_ansible_module_name = self._task.action"` (`plugins/action/__init__.py`)
and `basic.py` promotes it into `self._name`, which the `Unsupported
parameters for (%s)` message prints. That is the SOURCE spelling, so an FQCN
task prints the FQCN and a `collections:`-scoped bare `zypper:` task prints
the bare name (live-verified vs ansible-core 2.21.6 with both spellings).
`plugins/zypper.cr` hardcoded `"zypper"`, and `_module_name` could not fix
it: dispatch stores the RESOLVED name there, which is the FQCN for both
spellings. The same bug and fix shape as #2159 (deploy_helper).

**Fix.** `plugins/zypper.cr` prints `_ansible_action_name` (the spelling the
task wrote, handed to every plugin by the executor since #2159) in the
unsupported-parameters message. The same look at `AnsibleModule` also showed
its checks run unsupported-parameters LAST (a module surfaces its first
error, and `arg_spec.py` appends the UnsupportedError after every other
check), so a task carrying both a generated key and a missing `name:` fails
"missing required arguments: name" - the plugin's ported `validate_arguments`
now follows that order.

**Fixture.** The failing task is copied verbatim, with only what localhost
requires: `delegate_to: '{{ kpg_delegate }}'`/`delegate_facts:` dropped. The
module never touches the package state: the argspec check rejects the
generated keys before the module body runs, and `--check` (flags.txt) is how
the round ran it. `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6 plus community.general 12.5.0 - the version
`krikri-playbook-generator`'s `collection_pins` installs on a reference
host, and the one this plugin's `argument_spec` is ported from. The capture
tool's own scratch `HOME` hides `~/.ansible/collections` and falls back to
the collections bundled with the `ansible` package (community.general
13.5.1, which also declares `install_recommends`), so the capture ran with
`ANSIBLE_SITE_PACKAGES` pointed at a directory symlinking that package's
`ansible/` next to the pinned `ansible_collections/` tree; the tool's 2.21.6
check still applies. Recording from the bundled 13.5.1 would pin a supported
list krikri does not target and re-introduce a divergence the round then
reports.
