#!/usr/bin/python
DOCUMENTATION = """
module: inner_mod
short_description: A module only this collection provides
description: Reached through a relative import inside the collection.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, msg="inner-module-ran")


main()
