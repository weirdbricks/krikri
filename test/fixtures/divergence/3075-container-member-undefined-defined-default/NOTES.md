# 3075 - container member whose template bottoms out at undefined is undefined

- Issue: https://github.com/weirdbricks/krikri/issues/3075
- Class: tier 1 behaviour and tier 2 structured value (`is defined`/`default()` on a container member)

## What diverged

A container member whose stored template bottoms out at a missing name
(`d: {RedHat: "{{ missing_a }}/x"}`) was deferred by the lazy container walk
as its raw template text. Both `d['RedHat'] is defined` and
`d['RedHat'] | default('D')` then saw a defined string: krikri answered True
and failed on the raw leaf instead of rendering D. The role-shaped
`checkmk_agent_url` chain (`map[key] | default(map[key]) ...`) likewise
reported `is defined` True because the deferred leaf's raw text counted as a
resolved scalar.

## Why

`JinjaVarResolver` handed the deferred raw string to the engine as an ordinary
string. A deferred container member must reach the engine as an Undefined
carrying the leaf's own missing-name hint, so tolerant probes answer and any
consumer fails with the innermost name; the whole-span verdict probe must also
treat an Undefined result as unresolvable.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
