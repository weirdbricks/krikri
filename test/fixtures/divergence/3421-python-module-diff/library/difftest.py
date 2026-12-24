#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(), supports_check_mode=True)
    diff = None
    if module._diff:
        diff = {'before': 'old line\n', 'after': 'new line\n'}
    module.exit_json(changed=True, msg='seen=%s check=%s' % (module._diff, module.check_mode), diff=diff)


if __name__ == '__main__':
    main()
