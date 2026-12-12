"""A firewalld that is installed but NOT running: every D-Bus client use
raises, which is how the real module auto-detects `fw_offline`."""

from firewall.errors import FirewallError


class Rich_Rule:
    def __init__(self, rule_str=None, **_kwargs):
        self.rule_str = rule_str

    def __str__(self):
        return self.rule_str


class FirewallClientZoneSettings:
    def __init__(self, settings=None):
        self.settings = settings or []


class FirewallClient:
    def __init__(self, *args, **kwargs):
        raise FirewallError("org.fedoraproject.FirewallD1.Exception: FirewallD is not running")
