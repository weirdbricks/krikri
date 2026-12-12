"""A stand-in for python-apt, the library ansible.builtin.package_facts'
apt manager reads the package database through.

Why it exists: a fixture of "whatever this host has installed" would make the
case host-dependent (its dpkg status file decides the whole transcript), and
the facts' per-package origin/section/config-files filter cannot be produced
another way - the four records below are chosen so a dpkg-query-based reader
disagrees with apt on every one of them:

  alpha       installed normally, one repository.
  beta:i386   a foreign-architecture package: apt keys it "name:arch", and its
              version came from the host's SECOND repository (origin
              "linuxmint"), which is why origin is per package and not one
              Release-file value for the whole host.
  gamma       installed from a local .deb: apt lists no archive index for it,
              so python-apt reports the empty origin "".
  delta       present in the cache but NOT installed (a `deinstall ok
              config-files` leftover of a removal), which python-apt's
              is_installed excludes and `dpkg-query -W` would not.

Only the surface ansible's APT manager and krikri use is modelled: Cache()
with mapping access, is_installed, and installed.version/architecture/
section/origins[0].origin.
"""

_RECORDS = [
    ("alpha", {"installed": True, "version": "1:2.0-1", "arch": "amd64",
               "section": "utils", "origin": "Debian"}),
    ("beta:i386", {"installed": True, "version": "3.4-1", "arch": "i386",
                   "section": "libs", "origin": "linuxmint"}),
    ("gamma", {"installed": True, "version": "0.9~rc1", "arch": "all",
               "section": "gnome", "origin": ""}),
    ("delta", {"installed": False, "version": "5.0-1", "arch": "amd64",
               "section": "misc", "origin": "Debian"}),
]


class _Origin(object):
    def __init__(self, origin):
        self.origin = origin


class _Version(object):
    def __init__(self, record):
        self.version = record["version"]
        self.architecture = record["arch"]
        self.section = record["section"]
        self.origins = [_Origin(record["origin"])]


class _Package(object):
    def __init__(self, record):
        self.is_installed = record["installed"]
        self.installed = _Version(record)


class Cache(dict):
    def __init__(self):
        dict.__init__(self)
        for name, record in _RECORDS:
            self[name] = _Package(record)
