#!/usr/bin/python
DOCUMENTATION = """
module: ping
short_description: Shadows core ping in this collection
description: Lets a bare ping resolve to the collection inside a collection playbook.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, ping="collection-ping")


main()
