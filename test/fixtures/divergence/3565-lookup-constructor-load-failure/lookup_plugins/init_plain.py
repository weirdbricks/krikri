from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, *args, **kwargs):
        raise ValueError("init plain")

    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
