import os

def is_selinux_enabled():
    return int(os.environ.get("FAKE_SELINUX_ENABLED", "0"))

def selinux_getpolicytype():
    return [0, os.environ.get("FAKE_SELINUX_POLICYTYPE", "default")]

def security_getenforce():
    return int(os.environ.get("FAKE_SELINUX_ENFORCE", "1"))

def security_setenforce(value):
    return 0
