# A module that only names the helper package in a string constant.
import json

HELPERS = "ansible.module_utils.basic is what the helpers live in"
print(json.dumps({"changed": False, "msg": HELPERS}))
