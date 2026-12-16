# 2337 - macunha1.confluent_kafka: missing hostvars.get() fact block, plus a loop warning real never prints

- Issue: https://github.com/weirdbricks/krikri/issues/2337
- Role: `macunha1.confluent_kafka` (rocky), round `round29940347`, krikri
  0.9.3469 at commit ad2dfe49706c.

## What diverged

Both phases' final warning region differed, in two ways at once. Real printed

```
[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, ...
Origin: <WORK>/roles/macunha1.confluent_kafka/tasks/kafka.yaml:70:11
      host: >-
```

for the role's looped `wait_for` and nothing else; krikri printed that block
nowhere and instead ended with

```
[WARNING]: The loop variable 'item' is already in use.
Origin: <unknown>
```

## Why

1. **Missing block.** The task's `host: "{{ hostvars.get(zookeeper_host).
   ansible_all_ipv4_addresses | first }}"` fetches a gathered fact out of a
   `hostvars` entry through the Mapping accessor `.get(<host>)` rather than
   the `hostvars[<host>]` subscript the hostvars read scan already
   understood. ansible's `HostVars` is a `collections.abc.Mapping`, so `.get()`
   funnels through `__getitem__` and hands back the same deprecate-tagged
   per-host entry; the attribute read out of it warns exactly like the
   subscript spelling (live-verified vs 2.21.6).

2. **Extra warning.** The looped `include_tasks:` in the role's
   `zookeeper.yaml` threads its `item` (the found file path) into the included
   tasks' vars, so the included `services/systemd.yaml` task's
   `when: item.group is defined` reads a STRING's `.group` - undefined - and
   the whole task is skipped out of `run()` before `_run_loop` is ever
   entered. `_run_loop` is where `_check_loop_control` lives, so real printed
   nothing; krikri checked at loop-entry time and warned. A zero-item loop
   skips in `run()` the same way (also verified against real).

## Fix

`ConditionalEvaluator`'s hostvars read collector - the single detector every
INJECT_FACTS_AS_VARS emitter routes through - now recognises
`hostvars.get(<host>)` as a host-entry fetch (depth 2), so an attribute or
subscript read out of its result names the tagged fact, while a
`.get(<host>)` whose host the inventory lacks still stays silent like the
subscript spelling. And the loop-var collision warning is emitted only after
the loop source resolved to a non-empty list, i.e. the point real's
`_run_loop` is reached, from every call site.

## Case

The role's divergent `services/systemd.yaml` task and its `kafka.yaml`
`wait_for` loop task are shipped verbatim (the include task is the role's own
`with_first_found` spelling, whose item threading is what makes the included
task's `when:` skip). The case inventory carries no `kafka`/`zookeeper`
groups, exactly like a host outside them, so the included task stays a skip.
The wait_for loop targets a closed port with `timeout: 1`: it fails
identically in both engines and writes nothing, so the case runs on any Linux
box.

The wait_for target is the host's first non-loopback IPv4 address, so
`fakebin/ip` (reached through `env.txt`'s PATH) pins it to 0.0.0.0 (issue
#2952): this host, so the closed port refuses at once on any network and
nothing leaves the machine. A documentation address (192.0.2.x) would not do:
with a default route the connect hangs and `elapsed` moves from 1 to 2.
