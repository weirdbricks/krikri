# #3040 - random filter rejects Python ints wider than Int64

- Issue: https://github.com/weirdbricks/krikri/issues/3040
- Class: tier 1 behavioural bug - `random` fails on a Python int wider than Int64.

## What diverged

`n: 9999999999999999999999` reaches the `random` filter as a Python int wider
than Int64. ansible's `rand()` calls `Random(seed).randrange(0, n)` and renders
the arbitrary-precision result `1194680775655620165168`; krikri's engine
filter treated the bigint as a sequence and failed the task with `'int' object
is not iterable`.

## The case

The issue's failing task YAML verbatim. `expected.out` is real ansible-playbook
2.21.6's transcript, captured with `bin/krikri-capture-case`.
