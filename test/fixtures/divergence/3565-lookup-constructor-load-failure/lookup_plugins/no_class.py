from ansible.plugins.lookup import LookupBase


class Other(LookupBase):
    def run(self, terms, variables=None, **kwargs):
        return ["ran"]
