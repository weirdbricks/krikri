from dnf import exceptions

WITH_MODULES = False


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


class _Package:
    ARCH = "x86_64"
    EVR = "1.8.0-10.el9"
    FILE_EVR = "1.8.0-10.el9"

    def __init__(self, name):
        self.name = name
        self.arch = self.ARCH
        self._from_cmdline = True

    def __str__(self):
        return f"{self.name}-{self.EVR}.{self.arch}"


class _Transaction:
    def __init__(self, marked):
        self.install_set = [item if isinstance(item, _Package) else _Package(item) for item in marked]
        self.remove_set = []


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

    def install(self, spec, strict=True):
        if spec not in self._marked:
            self._marked.append(spec)
        return 1

    def add_remote_rpms(self, path_list, strict=True, progress=None):
        return [_Package("tree") for _path in path_list]

    def package_install(self, pkg, strict=True):
        if pkg not in self._marked:
            self._marked.append(pkg)
        return 1

    def resolve(self, allow_erasing=False):
        return bool(self._marked)

    @property
    def transaction(self):
        return _Transaction(self._marked)

    def download_packages(self, packages):
        pass

    def _sig_check_pkg(self, package):
        # dnf 4.14's _sig_check_pkg reports the untrusted-key status
        # (sigresult 3) as "a key might help" (gpgres 1) even for a
        # commandline package, with the file-naming text.
        return (1, f"Public key for {package.name}-{package.FILE_EVR}.{package.arch}.rpm is not trusted")

    def _get_key_for_package(self, po, askcb=None, fullaskcb=None):
        # dnf/base.py: a commandline package has no repo to read keys
        # from - and it raises ValueError, not dnf.exceptions.Error.
        msg = 'Unable to retrieve a key for a commandline package: %s'
        raise ValueError(msg % po)

    def do_transaction(self):
        return None

    def close(self):
        pass
