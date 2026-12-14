#!/usr/bin/python
DOCUMENTATION = """
module: debug
short_description: Never runs, core's debug action plugin wins
description: Pins that ansible-core's action-plugin names are not shadowed.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, msg="collection-debug-shadow-ran")


main()
