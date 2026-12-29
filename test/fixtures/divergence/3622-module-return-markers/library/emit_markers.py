#!/usr/bin/python3
from ansible.module_utils.basic import AnsibleModule
module = AnsibleModule(argument_spec={})
module.exit_json(
    changed=False,
    big="\ue000bigint:123",
    inf="\ue000nonfinite:Infinity",
    none="__crystal_ansible_none__",
    omit="__crystal_ansible_omit__",
)
