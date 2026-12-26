#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
import sys


def main():
    module = AnsibleModule(argument_spec=dict())
    module.exit_json(changed=False, executable=sys.executable)


if __name__ == '__main__':
    main()
