from dnf import exceptions

WITH_MODULES = False

RPM_MAGIC = b"\xed\xab\xee\xdb"


class _Substitutions(dict):
    def __init__(self):
        super().__init__(releasever="9")

    def update_from_etc(self, root):
        pass


class _Conf:
    def __init__(self):
        self.substitutions = _Substitutions()
        self.exclude = []
        self.disable_excludes = []
        self.strict = 1

    def read(self):
        pass

    def prepend_installroot(self, option):
        pass


class _Repos:
    def get_matching(self, pattern):
        return []

    def iter_enabled(self):
        return []

    def all(self):
        return self


class _Query:
    def __iter__(self):
        return iter(())

    def __bool__(self):
        return False

    def installed(self):
        return self

    def upgrades(self):
        return self

    def available(self):
        return self

    def filter(self, **kwargs):
        return self

    def run(self):
        return []


class _Sack:
    def query(self):
        return _Query()


class Base:
    def __init__(self):
        self.conf = _Conf()
        self.repos = _Repos()
        self.sack = _Sack()
        self._marked = []

    def setup_loggers(self):
        pass

    def init_plugins(self, *args, **kwargs):
        pass

    def pre_configure_plugins(self):
        pass

    def read_all_repos(self):
        pass

    def configure_plugins(self):
        pass

    def fill_sack(self, **kwargs):
        pass

    def add_remote_rpms(self, path_list, strict=True, progress=None):
        # dnf/base.py's add_remote_rpms -> libdnf's add_cmdline_package:
        # an unreadable/non-RPM file raises a plain dnf.exceptions.Error
        # whose text is "Could not open: <path>" (observed on Rocky 9 in
        # the robertdebock.atom round, ansible-core 2.21.6 + dnf 4.14.0).
        for path in path_list:
            try:
                with open(path, "rb") as handle:
                    magic = handle.read(4)
            except OSError:
                raise exceptions.Error(f"Could not open: {path}")
            if magic != RPM_MAGIC:
                raise exceptions.Error(f"Could not open: {path}")
        return []

    def _sig_check_pkg(self, package):
        return (0, "")

    def do_transaction(self):
        return None

    def close(self):
        pass
