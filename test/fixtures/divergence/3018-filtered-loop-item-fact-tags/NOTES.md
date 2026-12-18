# Issue #3018 - Keep loop-item fact tags through filtered loop sources

- Issue: https://github.com/weirdbricks/krikri/issues/3018
- Role: follow-up to `l3d.i3wm` (#3017)
- Class: output gap (missing INJECT_FACTS_AS_VARS blocks for a filtered loop source)

## What diverged

A list of dicts whose member reads a top-level fact is passed through a filter
in the loop source (`loop: "{{ users | flatten(1) }}"`). Real ansible renders
the leaf at its declaration, keeps the fact tag on the resolved item member,
and warns again for each later read (`owner:`, `group:`, `loop_control.loop_var`).
krikri suppressed the declaration block as an unreached filter operand and
lost the item's tagged path on the resolved dict, so all four blocks vanished.

## Case

The issue's failing task verbatim, with the created directory pointed into
the case scratch tree so it runs unprivileged on localhost. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
