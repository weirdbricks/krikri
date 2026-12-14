# #2792 - inventory_file/inventory_dir are per host

- Issue: https://github.com/weirdbricks/krikri/issues/2792
- Class: inventory magic vars (per-host declaring source)

**What diverged.** `inventory_file` and `inventory_dir` are PER HOST magic
vars in real ansible: `InventoryData.add_host` writes them as ordinary host
vars when it first sees a host, from the source being parsed at that moment,
so a host from `a.ini` reports `a.ini` and a host from `b.ini` reports
`b.ini`. krikri reported the last `-i` source (or the single directory
argument) for every host.

**Fixture.** The issue's own repro: `inventory.ini` (`[a] a1`) plus `b.ini`
(`[b] b1`), both hosts pinned to the local connection and
`/usr/bin/python3`, and the issue's `debug:` playbook. The second `-i`
comes from `flags.txt` (one CLI token per line, appended after the
harness's `-i inventory.ini`). `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`; each host reports its
own declaring file and that file's directory. A directory source works the
same way and is covered by `test/integration/inventory_sources_test.cr`,
which also pins first-source-wins for a host declared in two sources.
