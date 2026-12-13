#!/usr/bin/python
# A module that warns on every run, so a loop over it exercises the
# aggregate's warnings union: real extends the aggregate with each item's
# own list and does not dedupe.
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(text=dict(type='str', default='same warning')))
    module.warn(module.params['text'])
    module.exit_json(changed=False, msg='ok')


if __name__ == '__main__':
    main()
