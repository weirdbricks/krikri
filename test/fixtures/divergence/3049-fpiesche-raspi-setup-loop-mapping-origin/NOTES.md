# 3049 - fpiesche.raspi_setup: loop-source Origin points at the mapping key, not its value

- Issue: https://github.com/weirdbricks/krikri/issues/3049
- Role: `fpiesche.raspi_setup` (ubuntu), round round29960533
- Evidence: `logs___1797628036/fpiesche_raspi_setup/compare_cold.diff`
- Class: output gap (Origin column in the INJECT_FACTS_AS_VARS block)

## What diverged

The role's `Disable IPv6` task loops over a block sequence of mappings, and
its last item's `name` value reads `ansible_default_ipv4.interface`:

```yaml
loop:
    - name: net.ipv6.conf.lo.disable_ipv6
      value: 1
    - name: net.ipv6.conf.{{ network_interface | default(ansible_default_ipv4.interface) }}.disable_ipv6
      value: 1
```

Real ansible pins the deprecation at the value scalar that named the fact
(`tasks/main.yml:112:15` in the round), while krikri reported the mapping
key's start after `- ` (`112:9`).

## Why

`ResultDisplay.loop_source_origin` scanned the loop source's `- ` lines and
anchored the read at `val_indent + 3`, the item's own container start. For a
mapping item that is the key (`name`), not the stored YAML scalar VALUE that
named the fact. Real tags every stored scalar, so the block now resolves the
first value leaf under the loop key through `YamlSourceMap.leaf_naming`
before falling back to the line scan, matching scalar items, inline and
flow mapping items, nested leaves, and block scalars alike.

## Fixture

`roles/fpiesche.raspi_setup/tasks/main.yml` carries the round's failing task
verbatim, plus its `Reboot Pi` handler. `playbook.yml` pins
`network_interface: test0` (the item label would otherwise carry the
recording host's own interface name) and `disable_ipv6: false` (the task is
`when:`-gated, so the sysctl module never runs and nothing mutates the host,
while the loop source is still templated). `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
