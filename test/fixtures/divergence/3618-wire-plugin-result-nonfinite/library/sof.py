#!/usr/bin/python3
from ansible.module_utils.basic import AnsibleModule
def main():
    module = AnsibleModule(argument_spec={"kind": {"type": "str"}})
    k = module.params["kind"]
    if k == "inf":
        module.exit_json(changed=False, val=float("inf"))
    elif k == "nan":
        module.exit_json(changed=False, val=float("nan"))
    else:
        module.exit_json(changed=False, done=True)
main()
