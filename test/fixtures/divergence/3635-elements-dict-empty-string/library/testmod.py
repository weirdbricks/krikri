from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={'x': {'type': 'list', 'elements': 'dict'}})
    module.exit_json(changed=False)


if __name__ == '__main__':
    main()
