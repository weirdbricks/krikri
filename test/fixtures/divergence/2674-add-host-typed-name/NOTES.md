# #2674 - add_host's AddHost validation sees a whole-span template's type

- Issue: https://github.com/weirdbricks/krikri/issues/2674
- Class: executor param finalization + add_host action plugin

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri): a whole-span `{{ }}` template
keeps the expression's own type, so `add_host:`'s params reach the action
plugin as real Python values rather than rendered text:

- `name: "{{ 42 }}"` FAILS with `AddHost.host_name must be <class 'str'>
  instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>`
  (the New-style `_task.AddHost` result dataclass field validation).
- `groups: "{{ 5 }}"` FAILS with `Groups must be specified as a list.` (the
  int is truthy, and neither a `list` nor a `str`), with the action
  `obj=groups` cause block real prints.
- `ansible_port: "{{ 2200 }}"` succeeds and the host var is the INT 2200 -
  the registered `add_host` result's `host_vars` dumps it unquoted.

Before the fix krikri rendered all three as text, so no task failed and
`ansible_port` landed as `"2200"` (a str).
