import os

def is_selinux_enabled():
    return int(os.environ.get("FAKE_SELINUX_ENABLED", "1"))

def matchpathcon_fini():
    return 0
