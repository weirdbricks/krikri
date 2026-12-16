import sys
import types
import importlib.abc
import importlib.util


def _make_fake():
    m = types.ModuleType("ansible.module_utils.compat.selinux")
    m.is_selinux_enabled = lambda: 1
    m.is_selinux_mls_enabled = lambda: 0
    m.security_policyvers = lambda: 33
    m.selinux_getenforcemode = lambda: [0, 1]
    m.security_getenforce = lambda: 1
    m.selinux_getpolicytype = lambda: [0, "targeted"]
    return m


class _Finder(importlib.abc.MetaPathFinder, importlib.abc.Loader):
    def find_spec(self, fullname, path=None, target=None):
        if fullname == "ansible.module_utils.compat.selinux":
            return importlib.util.spec_from_loader(fullname, self)
        return None

    def create_module(self, spec):
        return _make_fake()

    def exec_module(self, module):
        pass


sys.meta_path.insert(0, _Finder())
