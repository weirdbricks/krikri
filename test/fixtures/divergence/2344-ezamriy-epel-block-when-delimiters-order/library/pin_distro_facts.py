#!/usr/bin/python3
"""Pinned distribution fact for the issue #2344 corpus case.

The transcript depends on ansible_distribution_major_version, which is the
replaying host's own. A module's ansible_facts entry is injected as a
top-level fact (and deprecation-tagged) exactly like a gathered one, so this
pins the value without taking away what the case is about.
"""

from ansible.module_utils.basic import AnsibleModule


def main():
    # AnsibleModule (not a bare print) so real ansible can pipeline it: with
    # this case's empty PATH there is no mkdir for a remote tmp directory.
    module = AnsibleModule(argument_spec={})
    module.exit_json(ansible_facts={"ansible_distribution_major_version": "7"})


if __name__ == "__main__":
    main()
