#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(
        secret=dict(type='str', no_log=True),
        text=dict(type='str'),
    ))
    module.exit_json(changed=False, msg='ok')


if __name__ == '__main__':
    main()
