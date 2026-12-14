#!/usr/bin/python
DOCUMENTATION = """
module: thing_mod
short_description: A module only this collection provides
description: Exercises action-directive module resolution in a collection playbook.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, msg="collection-module-ran")


main()
