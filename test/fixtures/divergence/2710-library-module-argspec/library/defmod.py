#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(
        num=dict(type='int', default='5'),
        flag=dict(type='bool', default='yes'),
    ))
    module.exit_json(changed=False, num=module.params['num'],
                     flag=module.params['flag'],
                     numtype=type(module.params['num']).__name__)


if __name__ == '__main__':
    main()
