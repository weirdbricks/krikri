#!/usr/bin/python
import json
from ansible.module_utils.basic import AnsibleModule

module = AnsibleModule(argument_spec=dict(
    vlans=dict(type='raw'),
    vals=dict(type='raw'),
    strs=dict(type='raw'),
    ints=dict(type='raw'),
    single=dict(type='raw'),
    omitted=dict(type='raw'),
    templated=dict(type='raw'),
    nested=dict(type='raw'),
))
p = module.params
module.exit_json(changed=False, out={k: p[k] for k in p})
