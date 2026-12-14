from __future__ import absolute_import, division, print_function
__metaclass__ = type

DOCUMENTATION = """
    name: task_stage_vars
    short_description: a vars plugin pinned to the task stage
    options:
      stage:
        default: task
"""

from ansible.plugins.vars import BaseVarsPlugin
from ansible.inventory.host import Host


class VarsModule(BaseVarsPlugin):
    def get_vars(self, loader, path, entities, cache=True):
        data = {}
        for entity in entities:
            if isinstance(entity, Host):
                data['task_stage_var'] = 'from-task-stage-plugin'
        return data
