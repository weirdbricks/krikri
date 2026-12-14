# #2718 - a host_list entry is never range-expanded

- Issue: https://github.com/weirdbricks/krikri/issues/2718
- Class: inventory parse (host_list source)

**What diverged.** Real's `host_list` plugin calls
`parse_address(entry, allow_ranges=False)` and, when that fails on a
bracketed range, adds the entry VERBATIM. So `-i 'web[01:03],'` is ONE host
literally named `web[01:03]`. krikri ran the same range expansion an INI
host line gets and invented `web01`, `web02`, `web03`, so `groups`/`all`
listed three hosts real never had (and a playbook naming the literal host
could not reach it).

**Fixture.** `flags.txt` supplies the issue's own host-list source as a
second `-i` (the harness always passes its default `-i localhost,` first),
and the play inspects the resulting `ungrouped`/`all` membership, which is
where the invented hosts showed up. `expected.out` was captured from real
ansible-core 2.21.6.

**Not covered here.** A bracketed entry keeps a `:port` suffix whole
(`web[01:03]:2222` is likewise one literal host) for the same reason; the
same no-expansion rule also applies to krikri's `plugin: host_list` YAML
`hosts:` list, which real has no option for.
