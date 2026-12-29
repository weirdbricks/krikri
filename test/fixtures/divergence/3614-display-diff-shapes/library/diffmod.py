#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
def main():
    m = AnsibleModule(argument_spec=dict(kind=dict(type='str', default='before_nil')))
    k = m.params['kind']
    if k == 'before_nil':
        d = [{'before': None, 'after': 'new\n', 'before_header': '/tmp/a', 'after_header': '/tmp/a'}]
    elif k == 'after_nil':
        d = [{'before': 'old\n', 'after': None, 'before_header': '/tmp/a', 'after_header': '/tmp/a'}]
    else:
        d = [{'before': {'a': 1}, 'after': 'text', 'before_header': 'b', 'after_header': 'a'}]
    m.exit_json(changed=True, diff=d)
if __name__ == '__main__':
    main()
