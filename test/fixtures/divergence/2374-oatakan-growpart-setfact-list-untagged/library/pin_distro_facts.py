#!/usr/bin/python3
"""Pinned distribution fact for the issue #2374 corpus case.

The transcript depends on ansible_distribution_major_version, which is the
replaying host's own. A module's ansible_facts entry is injected as a
top-level fact (and deprecation-tagged) exactly like a gathered one, so this
pins the value without taking away what the case is about.
"""

import json

if __name__ == "__main__":
    print(json.dumps({"changed": False, "ansible_facts": {"ansible_distribution_major_version": "9"}}))
