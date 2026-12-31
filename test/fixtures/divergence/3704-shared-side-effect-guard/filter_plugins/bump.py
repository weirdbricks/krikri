import os


def bump(value, path):
    p = os.path.join(path, "count_filter.txt")
    with open(p, "a") as f:
        f.write("x")
    return "[1]"


class FilterModule(object):
    def filters(self):
        return {"bump": bump}
