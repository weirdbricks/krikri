import os
import sys

# Krikri's transaction probe runs a `python -c "import base64;exec(...)"`
# program; real ansible's dnf module runs `-m ansible.module_utils._embed.dnf`
# and its interpreter probe runs `-c "import dnf"`. Recording only the former
# keeps the marker a direct witness of the redundant second solve.
if any("base64" in arg for arg in getattr(sys, "orig_argv", [])):
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    with open(os.path.join(root, "probe.marker"), "w") as marker:
        marker.write("ran\n")

import dnf.base
import dnf.const
import dnf.exceptions
import dnf.module.module_base
import dnf.package
import dnf.subject
import dnf.util
from dnf.base import Base
