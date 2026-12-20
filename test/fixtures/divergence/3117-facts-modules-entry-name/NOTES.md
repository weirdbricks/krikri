# 3117 - the failed_modules key is the FACTS_MODULES entry as written

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action + `setup`
- Class: structured output (registered result shape)

## What diverged

`ansible_facts_modules: [setup]` with a `gather_subset: [bogus]` task makes
real book the failure under `failed_modules["setup"]` and report "The
following modules failed to execute: setup." - the entry AS WRITTEN. The
default `['smart']` list expands to `ansible.legacy.setup`, which is where
that spelling's key comes from; krikri hardcoded it for every list, so an
explicit `[setup]` spelling reported "ansible.legacy.setup.".

## Why

Real's `failed[fact_module] = res` keys the payload by the list entry (the
module's invocation name for this gather), and the message joins those
same keys. The fix threads the entry name through the fact gatherer's
failure wrapper.

## Fixture

Minimal repro (explicit gather_facts task, `[setup]` spelling). The
`debug: var:` dump sorts its keys, so the pin is the wrapper's message and
key spelling. `expected.out` captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
