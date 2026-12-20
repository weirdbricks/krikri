from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(skipped=True, msg='skip_facts skipped on purpose', ansible_facts={'skip_fact': 'yes'})


main()
