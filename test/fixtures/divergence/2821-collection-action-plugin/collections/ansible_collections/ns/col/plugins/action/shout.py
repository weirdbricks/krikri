#!/usr/bin/python
DOCUMENTATION = """
name: shout
short_description: An action plugin only this collection provides
description: Exercises unqualified action-plugin resolution in a collection playbook.
author: krikri
"""

from ansible.plugins.action import ActionBase


class ActionModule(ActionBase):
    def run(self, tmp=None, task_vars=None):
        result = super(ActionModule, self).run(tmp, task_vars)
        result['changed'] = False
        result['msg'] = 'collection-action-shout-ran'
        return result
