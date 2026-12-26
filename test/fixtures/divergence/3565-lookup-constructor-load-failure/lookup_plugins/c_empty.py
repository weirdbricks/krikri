from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, *a, **k):
        raise ValueError()

    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
