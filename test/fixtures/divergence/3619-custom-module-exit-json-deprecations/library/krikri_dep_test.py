#!/usr/bin/python
# Issue #3619 repro: a custom module passes `deprecations` to exit_json in
# all three shapes _return_formatted normalizes (a mapping with
# collection_name, a mapping without, and a plain string).
from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(
        changed=False,
        deprecations=[
            {"msg": "custom module dep one", "version": "9.9", "collection_name": "acme.demo"},
            {"msg": "custom module dep two", "version": "8.8"},
            "plain string dep",
        ],
    )


if __name__ == '__main__':
    main()
