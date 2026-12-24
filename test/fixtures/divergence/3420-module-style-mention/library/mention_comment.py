# The module's docs point at the shared helpers in see from ansible.module_utils
# for the argument handling. No import is made, so ansible classifies it by its
# text alone: no import line, so it stays old-style and has no interpreter line.
import json

print(json.dumps({"changed": False, "msg": "mention_comment ran"}))
