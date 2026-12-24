#!/usr/bin/python3
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(x=dict(type='str', default='hi')))
    module.deprecate('widget is old', version='2.30', help_text='Use widget2.')
    module.exit_json(changed=False, stdout='out', stderr='')


main()
