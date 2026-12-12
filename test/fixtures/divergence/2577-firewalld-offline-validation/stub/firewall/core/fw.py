"""The offline Firewall the module falls back to once the D-Bus client is
unreachable. The case's tasks all stop at the module's permanent/immediate
validation, so only construction and start() are ever exercised."""


class Firewall:
    def __init__(self, offline=False, **_kwargs):
        self.offline = offline

    def start(self):
        pass

    def get_default_zone(self):
        return "public"
