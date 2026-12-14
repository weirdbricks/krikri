#!/usr/bin/python
DOCUMENTATION = """
name: away
short_description: An action plugin in a collection outside the play's default
description: Exercises FQCN action-plugin resolution.
author: krikri
"""

from ansible.plugins.action import ActionBase


class ActionModule(ActionBase):
    def run(self, tmp=None, task_vars=None):
        result = super(ActionModule, self).run(tmp, task_vars)
        result['changed'] = False
        result['msg'] = 'other-collection-action-away-ran'
        return result
