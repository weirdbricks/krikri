import os


def _bump(path, prefix):
    p = os.path.join(path, "count.txt")
    n = os.path.getsize(p) if os.path.exists(p) else 0
    with open(p, "a") as f:
        f.write("x")
    return prefix + str(n + 1)


def bump_int(value, path):
    return _bump(path, "")


def bump_str(value, path):
    return _bump(path, "c")


class FilterModule(object):
    def filters(self):
        return {"bump_int": bump_int, "bump_str": bump_str}
