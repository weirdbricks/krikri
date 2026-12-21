#!/usr/bin/python
from ansible.errors import AnsibleFilterError
from ansible.module_utils._text import to_bytes
import toml


class FilterModule(object):
    def filters(self):
        return {'nt_hash': self.nt_hash}

    def nt_hash(self, data):
        return toml.dumps(data)
