#!/usr/bin/python
# A genuine new-style module: its import line is what makes it so.
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(), supports_check_mode=True)
    module.exit_json(changed=False, msg="real_new ran")


if __name__ == '__main__':
    main()
