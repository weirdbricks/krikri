#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(num=dict(type='int')))
    module.exit_json(changed=False, num=module.params['num'])


if __name__ == '__main__':
    main()
