# #2097 - openmicroscopy.network-cloud-interfaces: check-mode loop order

- Issue: https://github.com/weirdbricks/krikri/issues/2097
- Role: `openmicroscopy.network-cloud-interfaces` (rocky, round
  round29933995 / `logs___1796038575`, check phase)
- Class: check-mode output gap - the per-item lines come out in a
  different order.

**What diverged.** The role's `network cloud | add nics` task loops over

```yaml
  with_items: >
    {{
      network_cloud_interfaces | default(ansible_interfaces) |
      select('search', network_cloud_interface_regex) | list
    }}
```

and `network cloud | start new nics` loops over that task's registered
`results`, so the order the items are listed in is the order the run
prints its `(item=...)` lines in. Real ansible's LinuxNetwork collector
builds `ansible_interfaces` by iterating
`glob.glob('/sys/class/net/*')`, and Python's glob keeps the directory's
raw readdir order instead of sorting it: the round's host listed `wlo1`
before `lo`, so its run printed `wlo1` first. krikri sorted
`Dir.children("/sys/class/net")`, so it always ran `lo` first and the
task's failed-item lines (and the `changed: ... => (item=...)` lines
above them) came out in the other order.

**Fix.** `FactsGatherer.list_network_interfaces` is now the one place
that lists the directory, and it does not sort - matching
`glob.glob`. `ansible_interfaces` and the per-interface `ansible_<iface>`
facts keep that order. A unit test pins the no-sort contract against a
directory whose readdir order is not alphabetical, since /sys/class/net
itself happens to be alphabetical on the recording host.

**Fixture.** The role's four `tasks/main.yml` tasks verbatim, with three
localhost adaptations: the `find` path and the template/copy destinations
point into the case's own absent `absent/` directory (so the case never
touches /etc/sysconfig or /etc/dhcp, and the tasks fail or report
`changed` exactly as the round's did), and `become: yes` is dropped for
the same reason. `flags.txt` carries `--check`, the phase the round
diverged in.

The loop names are pinned through `network_cloud_interfaces` (the same
escape hatch issue #2091's case uses): the fallback source is the
target's own `/sys/class/net` listing, whose set and readdir order differ
per host, so a recording made from the fact itself could only replay on
the machine it was captured on. The pin keeps the round's own item order
(`wlo1` then `lo`) and does not hide the fact read: rendering
`default(ansible_interfaces)` still evaluates `ansible_interfaces`, so
the INJECT_FACTS_AS_VARS deprecation still fires at the folded scalar's
`with_items: >` origin, and both engines print the two per-item failures
of `start new nics` in the loop's own order - the bytes this issue
diverged on. The gatherer's readdir order itself is pinned by the unit
test rather than by this transcript.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (this repo's parity target).
