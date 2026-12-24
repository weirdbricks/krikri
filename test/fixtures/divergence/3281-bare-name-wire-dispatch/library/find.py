#!/usr/bin/python
import json
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(paths=dict(type='list', elements='str'), name=dict(type='str')))
    module.exit_json(changed=False, paths=module.params['paths'], ptype=type(module.params['paths']).__name__, name=module.params.get('name'))


if __name__ == '__main__':
    main()
