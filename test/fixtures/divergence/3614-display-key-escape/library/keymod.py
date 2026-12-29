#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
def main():
    m = AnsibleModule(argument_spec=dict())
    m.exit_json(changed=True, **{'a"b': 1, 'c\\d': 2})
if __name__ == '__main__':
    main()
