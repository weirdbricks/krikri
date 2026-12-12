"""The second half of python-apt's import surface: ansible's APT manager
imports `apt` alone, but a python that cannot import apt_pkg has a broken
python3-apt install, so the engine's availability probe imports both. Nothing
here needs apt_pkg's API - its importability is the whole point.
"""


def init_config():
    pass
