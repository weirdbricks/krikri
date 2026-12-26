from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, *a, **k):
        try:
            import nope_mod
        except ImportError:
            raise AnsibleError("ctor fromnone") from None

    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
