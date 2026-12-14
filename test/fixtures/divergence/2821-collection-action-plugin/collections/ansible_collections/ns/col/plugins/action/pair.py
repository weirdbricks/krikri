#!/usr/bin/python
DOCUMENTATION = """
name: pair
short_description: An action plugin the collection ships beside a module of the same name
description: The action plugin is what real runs.
author: krikri
"""

from ansible.plugins.action import ActionBase


class ActionModule(ActionBase):
    def run(self, tmp=None, task_vars=None):
        result = super(ActionModule, self).run(tmp, task_vars)
        result['changed'] = False
        result['msg'] = 'collection-action-pair-ran'
        return result
