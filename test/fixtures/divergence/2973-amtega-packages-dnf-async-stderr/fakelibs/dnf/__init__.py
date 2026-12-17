import os
import sys

if os.environ.get("LC_ALL") == "zz_ZZ.UTF-8":
    sys.stderr.write("Failed to set locale, defaulting to C.UTF-8\n")

raise ImportError("No module named 'dnf'")
