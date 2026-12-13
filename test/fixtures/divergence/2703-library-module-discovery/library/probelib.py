#!/usr/bin/python
# A playbook-local python module. Real runs it through the same module
# machinery (and interpreter resolution) as a builtin module, so its first
# result carries the discovered-interpreter fact and warning.
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(text=dict(type='str', default='hi')))
    module.exit_json(changed=False, msg='ok %s' % module.params['text'])


if __name__ == '__main__':
    main()
