#!/usr/bin/python
# Issue #2710's module: a playbook-local python module whose argument_spec
# real ansible enforces in AnsibleModule.__init__ before the body runs.
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec=dict(text=dict(type='str')))
    module.exit_json(changed=False, msg='ok %s' % module.params['text'])


if __name__ == '__main__':
    main()
