from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, *a, **k):
        try:
            import nope_mod
        except ImportError as e:
            raise AnsibleError("ctor from") from e

    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
