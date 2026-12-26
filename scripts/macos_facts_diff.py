#!/usr/bin/env python3
"""Compare two setup fact dumps (real, krikri) taken moments apart on one Mac.

Fails on a fact real ansible has and krikri lacks or answers differently.
Facts that move between two runs are compared loosely or skipped.
"""
import json
import sys

# Time, load and per-process values: never equal across two runs.
SKIP = {
    "date_time", "uptime_seconds", "loadavg", "env", "python", "python_version",
    "module_setup", "gather_subset", "user_gecos", "memfree_mb", "memory_mb", "ansible_local",
}
# Free space moves while the job runs; a wrong struct layout is off by far more.
LOOSE = {"size_available": 0.10, "block_available": 0.10, "block_used": 0.10,
         "inode_available": 0.10, "inode_used": 0.10}


def close(a, b, tolerance):
    return abs(a - b) <= tolerance * max(abs(a), abs(b), 1)


def walk(path, real, ours, out):
    name = path[-1] if path else ""
    if isinstance(real, dict) and isinstance(ours, dict):
        for key, value in real.items():
            if not path and key in SKIP:
                continue
            if key not in ours:
                out.append(("MISSING", ".".join(map(str, path + [key])), value, None))
            else:
                walk(path + [key], value, ours[key], out)
    elif name == "mounts" and isinstance(real, list) and isinstance(ours, list):
        by_mount = {m.get("mount"): m for m in ours}
        for mount in real:
            other = by_mount.get(mount.get("mount"))
            if other is None:
                out.append(("MISSING", "mounts[%s]" % mount.get("mount"), mount, None))
            else:
                walk(["mounts[%s]" % mount.get("mount")], mount, other, out)
    elif name in LOOSE and isinstance(real, (int, float)) and isinstance(ours, (int, float)):
        if not close(real, ours, LOOSE[name]):
            out.append(("DIFFERENT", ".".join(map(str, path)), real, ours))
    elif name == "interfaces" and sorted(real) == sorted(ours):
        pass  # a set in ansible, so its order is arbitrary
    elif real != ours:
        out.append(("DIFFERENT", ".".join(map(str, path)), real, ours))


def main():
    real, ours = (json.load(open(p)) for p in sys.argv[1:3])
    out = []
    walk([], real, ours, out)
    print("%d facts from ansible, %d from krikri" % (len(real), len(ours)))
    for kind, path, a, b in out:
        print("%-9s %s\n    ansible: %.200s\n    krikri:  %.200s" % (kind, path, json.dumps(a), json.dumps(b)))
    print("%d fact differences" % len(out))
    return 1 if out else 0


sys.exit(main())
