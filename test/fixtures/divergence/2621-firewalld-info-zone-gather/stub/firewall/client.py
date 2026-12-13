import dbus


class FirewallError(Exception):
    pass


class _Settings:
    def __init__(self, zone):
        self.zone = zone

    def getTarget(self):
        return {"public": "default", "trusted": "ACCEPT", "internal": "%%REJECT%%"}[self.zone]

    def getIcmpBlockInversion(self):
        return self.zone == "trusted"

    def getInterfaces(self):
        return {"public": ["eth0"], "trusted": [], "internal": ["eth1", "eth2"]}[self.zone]

    def getSources(self):
        return {"public": ["172.16.30.0/24"], "trusted": [], "internal": ["192.0.2.0/24", "2001:db8::/32"]}[self.zone]

    def getServices(self):
        return {"public": ["ssh", "dhcpv6-client"], "trusted": [], "internal": ["dns"]}[self.zone]

    def getPorts(self):
        return {"public": [("22", "tcp"), ("80", "tcp")], "trusted": [], "internal": [("514", "udp")]}[self.zone]

    def getProtocols(self):
        return {"public": ["icmp"], "trusted": [], "internal": ["ipv6-icmp", "gre"]}[self.zone]

    def getMasquerade(self):
        return self.zone == "internal"

    def getForwardPorts(self):
        return {
            "public": [],
            "trusted": [],
            "internal": [("80", "tcp", "8080", ""), ("53", "udp", "5353", "192.0.2.1")],
        }[self.zone]

    def getSourcePorts(self):
        return {"public": [], "trusted": [], "internal": [("30000", "tcp")]}[self.zone]

    def getIcmpBlocks(self):
        return {"public": [], "trusted": ["echo-request"], "internal": []}[self.zone]

    def getRichRules(self):
        return {
            "public": ["rule family=\"ipv4\" source address=\"203.0.113.0/24\" reject"],
            "trusted": [],
            "internal": [
                "rule family=\"ipv4\" forward-port port=\"443\" protocol=\"tcp\" to-port=\"8443\"",
                "rule family=\"ipv6\" source address=\"2001:db8::/32\" accept",
            ],
        }[self.zone]

    def getForward(self):
        return self.zone == "internal"


class FirewallClient:
    ZONES = ["public", "trusted", "internal"]

    def getDefaultZone(self):
        return "public"

    def getZones(self):
        return list(self.ZONES)

    def getActiveZones(self):
        return {"public": ["eth0"], "internal": ["eth1", "eth2"]}

    def getZoneSettings(self, zone):
        if zone not in self.ZONES:
            raise dbus.exceptions.DBusException(
                "org.freedesktop.DBus.Error.InvalidArgs: INVALID_ZONE: %s" % zone)
        return _Settings(zone)
