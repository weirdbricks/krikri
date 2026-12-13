# #2719 - only the last `-i` inventory source was parsed

- Issue: https://github.com/weirdbricks/krikri/issues/2719
- Class: inventory parse (repeated `-i` source merging)

**What diverged.** `-i` is repeatable and real ansible merges every source.
krikri overwrote `inventory_file` with the last `-i` value and parsed only
that one, so `ansible-playbook -i a.ini -i b.ini` ran on `b1` alone while
real ran on `a1` and `b1`.

**Fixture.** The issue's own repro: `inventory.ini` (`[a] a1`) and
`second-inventory.ini` (`[b] b1`), both pinned to the local connection and
`/usr/bin/python3`. The second `-i` comes from `flags.txt` (one CLI token
per line). `expected.out` was captured from real ansible-core 2.21.6 and
shows both hosts' `group_names` and a two-host recap.
