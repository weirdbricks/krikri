#!/usr/bin/python3
from ansible.module_utils.basic import AnsibleModule
def main():
    module = AnsibleModule(argument_spec={"kind": {"type": "str"}})
    k = module.params["kind"]
    if k == "surrogate":
        module.exit_json(changed=False, msg="pre\udcffpost")
    else:
        module.fail_json(msg="pre\udcff\udcfe post")
main()
