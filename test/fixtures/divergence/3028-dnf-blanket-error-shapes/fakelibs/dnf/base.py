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

    def __init__(self, name):
        self.name = name
        self.arch = self.ARCH

    def __str__(self):
        return f"{self.name}-{self.EVR}.{self.arch}"


class _Transaction:
    def __init__(self, marked):
        self.install_set = [_Package(name) for name in marked]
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

    def resolve(self, allow_erasing=False):
        return bool(self._marked)

    @property
    def transaction(self):
        return _Transaction(self._marked)

    def download_packages(self, packages):
        # dnf/base.py _select_remote_pkgs' local-repo verification error -
        # a PLAIN dnf.exceptions.Error that escapes the script's
        # DownloadError catch into the blanket `except Exception`.
        if any(str(pkg).startswith("tree") for pkg in packages):
            raise exceptions.Error("Some packages from local repository have incorrect checksum")

    def _sig_check_pkg(self, package):
        return (0, "")

    def do_transaction(self):
        # dnf/base.py _run_transaction's global-failure raise (rpm could
        # not run the transaction at all).
        raise exceptions.Error("Could not run transaction.")

    def close(self):
        pass
