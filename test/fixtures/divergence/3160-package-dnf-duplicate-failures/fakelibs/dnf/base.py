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

    def update_cache(self):
        pass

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
        if spec == "mariadb-devel":
            raise exceptions.MarkingError(
                "All matches were filtered out by modular filtering for argument: %s" % spec)
        raise exceptions.MarkingError("No match for argument: %s" % spec)

    def resolve(self, allow_erasing=False):
        return False

    def close(self):
        pass
