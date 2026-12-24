# 3526 - a name whose filter fails at run time, and undefined names

- Issue: https://github.com/weirdbricks/krikri/issues/3526
- Class: output text - warning wording/count and banner differ from real ansible

## What real does (ansible-core 2.21.6)

A filter that RUNS and raises is a runtime failure: one error carrying the plugin-failure detail bare (no "Error rendering template:" prefix, no truncation marker), and the surrounding name text survives. Undefined variables likewise splice in place, one error each, no truncation.

## What krikri did

The runtime filter failure was wrapped in "Error rendering template:" and followed by a spurious truncation error, dropping the trailing text.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore).
