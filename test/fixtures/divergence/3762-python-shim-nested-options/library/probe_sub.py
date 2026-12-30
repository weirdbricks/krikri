from ansible.module_utils.basic import AnsibleModule

def main():
    module = AnsibleModule(argument_spec={
        'x': {'type': 'list', 'elements': 'dict', 'options': {'a': {'type': 'str'}}}
    })
    module.exit_json(changed=False, x=module.params['x'])

if __name__ == '__main__':
    main()
