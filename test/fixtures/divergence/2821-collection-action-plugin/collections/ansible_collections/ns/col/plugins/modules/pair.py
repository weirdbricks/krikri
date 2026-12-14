#!/usr/bin/python
DOCUMENTATION = """
module: pair
short_description: A module the collection also ships beside its action plugin
description: Exercises action-over-module precedence.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, msg="collection-module-pair-ran")


main()
