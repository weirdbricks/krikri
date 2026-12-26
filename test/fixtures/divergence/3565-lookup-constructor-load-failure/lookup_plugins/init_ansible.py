from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, *args, **kwargs):
        raise AnsibleError("init refused")

    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
