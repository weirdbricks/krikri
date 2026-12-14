#!/usr/bin/python
DOCUMENTATION = """
name: ping
short_description: An action plugin shadowing a builtin module name
description: Exercises action-plugin-over-builtin-module precedence.
author: krikri
"""

from ansible.plugins.action import ActionBase


class ActionModule(ActionBase):
    def run(self, tmp=None, task_vars=None):
        result = super(ActionModule, self).run(tmp, task_vars)
        result['changed'] = False
        result['msg'] = 'collection-action-ping-ran'
        return result
