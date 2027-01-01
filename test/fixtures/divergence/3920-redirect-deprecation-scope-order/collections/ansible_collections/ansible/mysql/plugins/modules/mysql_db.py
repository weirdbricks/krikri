#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(state=dict(), name=dict()))
    module.exit_json(changed=False)


if __name__ == '__main__':
    main()
