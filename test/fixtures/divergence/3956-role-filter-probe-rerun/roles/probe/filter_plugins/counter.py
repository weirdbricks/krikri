import os


def bump(value, path):
    p = os.path.join(path, "count.txt")
    n = 0
    if os.path.exists(p):
        with open(p) as f:
            n = int(f.read().strip() or "0")
    with open(p, "w") as f:
        f.write(str(n + 1))
    return str(n + 1)


class FilterModule(object):
    def filters(self):
        return {"bump": bump}
