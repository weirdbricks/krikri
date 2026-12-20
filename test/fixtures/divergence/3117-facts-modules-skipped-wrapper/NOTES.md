# 3117 - the skipped_modules wrapper over a skipping fact module

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action + a playbook-adjacent `library/` module
- Class: tier-1 behaviour (skip shape + structured output)

## What diverged

A FACTS_MODULES entry that reports `skipped` collects into the gather_facts
action's skipped_modules wrapper: the result carries "The following modules
were skipped: skip_facts." with the module's own result under
`skipped_modules`, and when EVERY entry skipped the whole task is marked
skipped (`skipping: [localhost]`, recap skipped=1). krikri always ran its
native setup body, gathered full facts and reported ok.

## Why

Real's `run()` books `skipped[<entry>] = res` and sets `result['msg']`/
`result['skipped_modules']` (plus `result['skipped']` when the collection
covers every entry) - the symmetric half of the failed_modules wrapper.
The entry is a playbook-adjacent `library/skip_facts.py`: a custom module is
the one reliably-skipping shape, and the dispatch runs it through the
py_module plugin with the source embedded exactly like a direct task's
role-private module.

## Fixture

Minimal repro (explicit gather_facts task, one library/ entry). The
registered payload dump keeps the module's own keys in real's export order.
`expected.out` captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
