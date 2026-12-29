#!/usr/bin/python3
from ansible.module_utils.basic import AnsibleModule
def main():
    module = AnsibleModule(argument_spec={"kind": {"type": "str"}})
    k = module.params["kind"]
    if k == "list":
        module.fail_json(msg=["a", 1])
    elif k == "dict":
        module.fail_json(msg={"k": 1})
    elif k == "none":
        module.fail_json(msg=None)
    elif k == "bool":
        module.fail_json(msg=False)
    elif k == "exitlist":
        module.exit_json(changed=False, msg=["a", 1])
    elif k == "exitzero":
        module.exit_json(changed=False, msg=0)
    else:
        module.fail_json(msg="plain")
main()
