#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(color=dict(type='str', choices=['red', 'blue'], default='red')))
    module.exit_json(changed=False, color=module.params['color'])


if __name__ == '__main__':
    main()
