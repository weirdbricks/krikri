#!/usr/bin/python3
"""Pins the distro facts this corpus case reads (issue #2951).

A module's `ansible_facts` are injected as top-level facts just like
setup's, so reading them still raises the INJECT_FACTS_AS_VARS
deprecation the case is about. set_fact, play vars and -e would not.
"""

import json

if __name__ == "__main__":
    print(json.dumps({"changed": False, "ansible_facts": {"ansible_os_family": "Debian", "ansible_distribution": "Debian", "ansible_distribution_release": "bookworm", "ansible_distribution_major_version": "12"}}))
