# #2137 - pescobar.upgrade_all_packages: a commented `when:` item's deprecation block is missing

- Issue: https://github.com/weirdbricks/krikri/issues/2137
- Role: `pescobar.upgrade_all_packages` (ubuntu, round round29935169)
- Class: output gap - a missing INJECT_FACTS_AS_VARS deprecation block

**What diverged.** The role's "Debian/Ubuntu | Reboot the machine if needed"
gates on a four-item `when:` list whose last two items each read the
top-level `ansible_virtualization_type` fact, and each carries a trailing
YAML comment:

```yaml
  - not ansible_virtualization_type == "docker"       # skip reboot if this is a CI test in a container
  - not ansible_virtualization_type == "containerd"   # skip reboot if this is a CI test in a container
```

Real evaluates and warns for both items, printing one block per item (the
round's cold phase had `tasks/main.yml:62:11` and `:63:11`). Krikri printed
only the first: `ResultDisplay.conditional_value_origin` folded the item
lines but kept the trailing comment, so the item text never equalled the
clause real templated (YAML ends a plain scalar at the comment). The
by-name fallback then pinned BOTH items at the first item naming the fact,
and the per-Origin dedupe dropped the second block as a duplicate.

**Fix.** The folded item text drops its trailing YAML comment (quote-aware,
so a `#` inside a quoted scalar stays), so the evaluated clause matches its
own item and each item reports its own Origin.

**Fixture.** The failing task is kept verbatim, asking `debug` instead of
`reboot:` (the module needs a real host and the divergence is only the
conditional's deprecation blocks). The role's stat of `/var/run/reboot-required`
points at the play's own directory so the list's first item is true on any
host and evaluation reaches the two fact-reading items instead of
short-circuiting; the role's `upgrade_all_packages_reboot` default is kept.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Host independence (#2950).** `ansible_virtualization_type` is pinned by
`library/pin_virtualization_facts.py`; the case's `when:` excludes container
guests, and CI runs the suite in one. `expected.out` re-recorded.
