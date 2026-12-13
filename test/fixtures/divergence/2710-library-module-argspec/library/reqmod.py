#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(needed=dict(type='str', required=True)))
    module.exit_json(changed=False, msg='ok %s' % module.params['needed'])


if __name__ == '__main__':
    main()
