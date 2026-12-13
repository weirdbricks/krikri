import json
import os

from firewall.errors import FirewallError

SERVICES = {"ssh", "dhcpv6-client", "dns", "http", "https", "nfs"}

STATE = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "fake-state.json")


def _load():
    with open(STATE) as handle:
        return json.load(handle)


def _save(state):
    with open(STATE, "w") as handle:
        json.dump(state, handle, indent=2, sort_keys=True)


def _err(message):
    # A firewalld-dæmon error reaches the module over D-Bus, and the
    # exception's own text carries the D-Bus error name - that prefix is
    # part of every live-daemon failure message the module prints.
    raise FirewallError("org.fedoraproject.FirewallD1.Exception: " + message)


def _zone(state, zone):
    if zone not in state["zones"]:
        _err("INVALID_ZONE: %s" % zone)
    return state["zones"][zone]


class Rich_Rule:
    def __init__(self, rule_str=None, **_kwargs):
        self.rule_str = rule_str

    def __str__(self):
        return self.rule_str


class FirewallClientZoneSettings:
    def __init__(self, settings=None):
        self.settings = settings or []

    def getServices(self):
        return []


class _ZoneHandle:
    def __init__(self, name, state):
        self.name = name
        self._state = state

    def get_property(self, name):
        return self.name if name == "name" else None

    def getSettings(self):
        return FirewallClientZoneSettings()

    def update(self, settings):
        pass


class FirewallClient:
    def __init__(self, *args, **kwargs):
        self.connected = True

    # --- daemon state queries -------------------------------------------------
    def getDefaultZone(self):
        return _load()["default_zone"]

    def config(self):
        return self

    def listZones(self):
        return list(_load()["zones"].keys())

    def getZone(self, zone):
        _zone(_load(), zone)
        return _ZoneHandle(zone, _load())

    def getZoneByName(self, zone):
        _zone(_load(), zone)
        return _ZoneHandle(zone, _load())

    def getServices(self, zone):
        return list(_zone(_load(), zone)["services"])

    def getProtocols(self, zone):
        return list(_zone(_load(), zone)["protocols"])

    def getInterfaces(self, zone):
        return list(_zone(_load(), zone)["interfaces"])

    def getSources(self, zone):
        return list(_zone(_load(), zone)["sources"])

    def getIcmpBlocks(self, zone):
        return list(_zone(_load(), zone)["icmp_blocks"])

    def getRichRules(self, zone):
        return list(_zone(_load(), zone)["rich_rules"])

    def queryPort(self, zone=None, port=None, protocol=None, **_kwargs):
        return [port, protocol] in _zone(_load(), zone)["ports"]

    def queryForwardPort(self, zone=None, port=None, protocol=None, toport=None, toaddr=None, **_kwargs):
        return [port, protocol, toport, toaddr or ""] in _zone(_load(), zone)["forward_ports"]

    def queryMasquerade(self, zone):
        return bool(_zone(_load(), zone)["masquerade"])

    def queryForward(self, zone):
        return bool(_zone(_load(), zone)["forward"])

    def queryIcmpBlockInversion(self, zone):
        return bool(_zone(_load(), zone)["icmp_block_inversion"])

    # --- daemon state changes -------------------------------------------------
    def addService(self, zone, service, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        if service not in SERVICES:
            _err("INVALID_SERVICE: Zone '%s': '%s' not among existing services" % (zone, service))
        if service in entry["services"]:
            _err("ZONE_ALREADY_SET: service '%s' already in zone '%s'" % (service, zone))
        entry["services"].append(service)
        _save(state)

    def removeService(self, zone, service):
        state = _load()
        entry = _zone(state, zone)
        if service not in entry["services"]:
            _err("NOT_ENABLED: service '%s' not in zone '%s'" % (service, zone))
        entry["services"].remove(service)
        _save(state)

    def addProtocol(self, zone, protocol, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        if protocol in entry["protocols"]:
            _err("ZONE_ALREADY_SET: protocol '%s' already in zone '%s'" % (protocol, zone))
        entry["protocols"].append(protocol)
        _save(state)

    def removeProtocol(self, zone, protocol):
        state = _load()
        entry = _zone(state, zone)
        entry["protocols"].remove(protocol)
        _save(state)

    def addPort(self, zone, port, protocol, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        if [port, protocol] in entry["ports"]:
            _err("ZONE_ALREADY_SET: port '%s/%s' already in zone '%s'" % (port, protocol, zone))
        entry["ports"].append([port, protocol])
        _save(state)

    def removePort(self, zone, port, protocol):
        state = _load()
        entry = _zone(state, zone)
        entry["ports"].remove([port, protocol])
        _save(state)

    def addSource(self, zone, source):
        state = _load()
        entry = _zone(state, zone)
        if source in entry["sources"]:
            _err("ZONE_ALREADY_SET: source '%s' already in zone '%s'" % (source, zone))
        entry["sources"].append(source)
        _save(state)

    def removeSource(self, zone, source):
        state = _load()
        entry = _zone(state, zone)
        entry["sources"].remove(source)
        _save(state)

    def addIcmpBlock(self, zone, icmp_block, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        if icmp_block not in ("echo-request", "echo-reply"):
            _err("INVALID_ICMPTYPE: %s" % icmp_block)
        if icmp_block in entry["icmp_blocks"]:
            _err("ZONE_ALREADY_SET: icmp-block '%s' already in zone '%s'" % (icmp_block, zone))
        entry["icmp_blocks"].append(icmp_block)
        _save(state)

    def removeIcmpBlock(self, zone, icmp_block):
        state = _load()
        entry = _zone(state, zone)
        entry["icmp_blocks"].remove(icmp_block)
        _save(state)

    def addRichRule(self, zone, rule, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        if rule in entry["rich_rules"]:
            _err("ZONE_ALREADY_SET: rich rule '%s' already in zone '%s'" % (rule, zone))
        entry["rich_rules"].append(rule)
        _save(state)

    def removeRichRule(self, zone, rule):
        state = _load()
        entry = _zone(state, zone)
        entry["rich_rules"].remove(rule)
        _save(state)

    def addMasquerade(self, zone):
        state = _load()
        _zone(state, zone)["masquerade"] = True
        _save(state)

    def removeMasquerade(self, zone):
        state = _load()
        _zone(state, zone)["masquerade"] = False
        _save(state)

    def addForward(self, zone):
        state = _load()
        _zone(state, zone)["forward"] = True
        _save(state)

    def removeForward(self, zone):
        state = _load()
        _zone(state, zone)["forward"] = False
        _save(state)

    def addIcmpBlockInversion(self, zone):
        state = _load()
        _zone(state, zone)["icmp_block_inversion"] = True
        _save(state)

    def removeIcmpBlockInversion(self, zone):
        state = _load()
        _zone(state, zone)["icmp_block_inversion"] = False
        _save(state)

    def addForwardPort(self, zone, port, protocol, toport, toaddr, timeout=0):
        state = _load()
        entry = _zone(state, zone)
        entry["forward_ports"].append([port, protocol, toport, toaddr or ""])
        _save(state)

    def removeForwardPort(self, zone, port, protocol, toport, toaddr):
        state = _load()
        entry = _zone(state, zone)
        entry["forward_ports"].remove([port, protocol, toport, toaddr or ""])
        _save(state)

    def changeZoneOfInterface(self, zone, interface):
        state = _load()
        _zone(state, zone)
        for entry in state["zones"].values():
            if interface in entry["interfaces"]:
                entry["interfaces"].remove(interface)
        state["zones"][zone]["interfaces"].append(interface)
        _save(state)

    def removeInterface(self, zone, interface):
        state = _load()
        _zone(state, zone)["interfaces"].remove(interface)
        _save(state)
