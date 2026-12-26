from ansible.errors import AnsibleError
from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def run(self, terms, variables=None, **kwargs):
        kind = terms[0] if terms else ''
        if kind == 'value':
            raise ValueError('bad value')
        if kind == 'from':
            try:
                int('x')
            except ValueError as e:
                raise AnsibleError('outer failed') from e
        if kind == 'ctx':
            try:
                int('x')
            except ValueError:
                raise AnsibleError('outer failed again')
        if kind == 'str':
            return 'notalist'
        raise AnsibleError('run refused')
