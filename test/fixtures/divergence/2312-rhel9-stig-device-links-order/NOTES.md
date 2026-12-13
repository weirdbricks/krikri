# #2312 - the `links` subdict of a gathered block device, in real's key order

- Issue: https://github.com/weirdbricks/krikri/issues/2312
- Role: `ansible-lockdown.rhel9_stig` (rocky host, round `logs___1796375226`,
  round29939660)
- Class: output differs - same bytes, different order

**What diverged.** `tasks/prelim.yml`'s "PRELIM | Discover removable devices"
is a `set_fact` looping over
`{{ ansible_facts['devices'] | dict2items }}`, and ansible prints the item of
a skipped (and an ok) loop task in full, so the round's transcript carries the
entire device dict:

```
- skipping: [testhost] => (item={'key': 'vda', 'value': {'virtual': 1, 'links': {'ids': [], 'uuids': [], 'labels': [], 'masters': []}, ...}})
+ skipping: [testhost] => (item={'key': 'vda', 'value': {'virtual': 1, 'links': {'ids': [], 'labels': [], 'masters': [], 'uuids': []}, ...}})
```

Same 2285 bytes on both sides, only the `links` subdict's key order differed -
krikri emitted it alphabetically (ids, labels, masters, uuids).

**Why real is ids, uuids, labels, masters.** `linux.py`'s
`get_device_facts` copies the subdict straight out of
`iteritems(self.get_all_device_links())`, and that method builds the dict in
`ids`, `uuids`, `labels`, `masters` order. The partitions' own `links` subdict
is filled from the same loop, so it carries the same order.

**Fixture.** The role's task cannot be replayed verbatim: its item line is the
recording host's own disks (model, serial, sizes, partition and link names),
which only replay on the machine that recorded them (the same reason
`2287-buluma-debug-device-facts` narrows `debug: var: vars`). The case keeps
the fact gather and prints the part that diverged - the key order of every
device's and partition's `links` subdict - through `dict2items | map(attribute=
'key') | unique`, which keeps first-seen order and is the same on any host,
since every device carries all four keys.

**Fix.** `FactsGatherer#device_link_lists` (which fills both the device-level
and the partition-level subdict) now iterates in real's order instead of
alphabetically. `test/unit/facts_gatherer_test.cr` pins the same order over a
fake sysfs tree.

**Not this case's root cause.** The same round also diverged on
`RHEL-09-215045` (removing the `gssproxy` package: real `changed`, krikri
`ok`) - real host package state, and what cut the warm phase's `/etc/passwd`
split from 24 to 26 entries. That is a separate host-state divergence.
