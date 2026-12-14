#!/usr/bin/python
DOCUMENTATION = """
name: debug
short_description: An action plugin shadowing a builtin action-plugin name
description: Exercises collection-action-over-builtin-action precedence.
author: krikri
"""

from ansible.plugins.action import ActionBase


class ActionModule(ActionBase):
    def run(self, tmp=None, task_vars=None):
        result = super(ActionModule, self).run(tmp, task_vars)
        result['changed'] = False
        result['msg'] = 'collection-action-debug-ran'
        result['_ansible_verbose_always'] = True
        return result
