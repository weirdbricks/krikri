#!/usr/bin/python3
"""Pins the virtualization fact this corpus case gates on (issue #2950).

The case's `when:` excludes container guests, so it took the other branch when
the suite ran in a container. A module's `ansible_facts` are injected as
top-level facts just like setup's, so reading them still raises the
INJECT_FACTS_AS_VARS deprecation the case is about.
"""

import json

if __name__ == "__main__":
    print(json.dumps({"changed": False, "ansible_facts": {"ansible_virtualization_type": "kvm"}}))
