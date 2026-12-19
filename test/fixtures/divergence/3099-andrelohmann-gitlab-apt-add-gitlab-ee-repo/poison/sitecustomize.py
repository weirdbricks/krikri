import os
import sys

# Real's respawn probe runs `python -c "import <bindings>, ansible.module_utils.basic"`
# with its ansiballz payload zip first on PYTHONPATH, so that companion import
# always resolves on the target. krikri has no payload; shadow ansible only for
# a python -c probe without such a zip, leaving the controller and module
# processes (argv[0] is not "-c") on the real package.
if sys.argv[:1] == ["-c"]:
    path = os.environ.get("PYTHONPATH", "")
    if not any(entry.endswith(".zip") and "ansible_" in entry for entry in path.split(":")):
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "probe_shadow"))
