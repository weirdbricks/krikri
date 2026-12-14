#!/usr/bin/python
DOCUMENTATION = """
module: ping
short_description: Shadows ansible.builtin.ping while the collection is the default
description: Distinguishes the collection's module from core's.
author: krikri
options: {}
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    module = AnsibleModule(argument_spec={})
    module.exit_json(changed=False, ping="collection-ping")


main()
