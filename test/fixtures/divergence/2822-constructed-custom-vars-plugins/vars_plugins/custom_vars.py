from __future__ import absolute_import, division, print_function
__metaclass__ = type

import os

from ansible.plugins.vars import BaseVarsPlugin
from ansible.inventory.host import Host
from ansible.inventory.group import Group


class VarsModule(BaseVarsPlugin):
    def get_vars(self, loader, path, entities, cache=True):
        data = {}
        for entity in entities:
            if isinstance(entity, Host):
                data['custom_host_only'] = 'custom-host-value'
                data['conflict_host'] = 'from-plugin'
                data['custom_seen_dir'] = os.path.basename(path)
            elif isinstance(entity, Group):
                data['custom_group_seen'] = entity.name
                if entity.name == 'app':
                    data['conflict_group'] = 'from-plugin'
        return data
