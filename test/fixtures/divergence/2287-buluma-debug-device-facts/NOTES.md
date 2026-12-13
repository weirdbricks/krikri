# 2287 - buluma.debug: `debug: var: vars`

- Issue: https://github.com/weirdbricks/krikri/issues/2287
- Role: `buluma.debug` (rocky, round29938623, check mode)
- Task: `buluma.debug : Show vars` - `ansible.builtin.debug: var: vars`

## What diverged

The role's last task dumps the whole variable scope, so every gap in the
fact set shows up in one transcript. In the round's diff the device facts
were structurally wrong, not just noisy:

- `ansible_device_links` carried an invented `disks` key (device -> link
  names) and no `masters`, and its `ids`/`uuids`/`labels` maps were
  inverted: real maps a DEVICE to the sorted list of link names resolving
  to it, krikri mapped a link name to its device.
- every `ansible_devices.<disk>` entry was missing `holders`, `host`,
  `links`, `sas_address`, `sas_device_handle`, `scheduler_mode`,
  `support_discard`, `vendor` (and `serial` when present), carried
  `virtual` as a string guessed from the device name instead of ansible's
  0/1 int, and reported `sectorsize` from `physical_block_size` where real
  reads `logical_block_size`.
- every partition carried an invented `name` key and none of `holders`,
  `links`, `sectorsize`, `uuid`; its `start` was an int where real passes
  the sysfs string through.

## What the case asserts

`debug: var: vars` cannot be pinned verbatim - its values are the recording
host's own disks (`serial`, `model`, sizes), which would only replay on the
machine that recorded it. So the case keeps the fact gather and prints the
host-INDEPENDENT parts of the dict that were wrong: `ansible_device_links`'
key set, the key set of every device's `links` subdict, and the union of
partition keys. The per-device top-level key set (including the
`serial`/`wwn` keys that exist only for some hardware) is pinned by the
fake-sysfs spec in `test/unit/facts_gatherer_test.cr`.

Run with `--check`, like the round that found it.
