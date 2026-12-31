# 3668 - shuffle treats falsy seeds (0, false, '') as seeded shuffles

- Issue: https://github.com/weirdbricks/krikri/issues/3668
- Class: Jinja shuffle filter seed truthiness

## What diverged

Python's `mathstuff.py:randomize_list` gates seeding on `if seed:`, so
falsy seeds - 0, `False`, `''` (and `0.0`, `[]`, `{}`) - fall back to
unseeded `random.shuffle`. krikri checked `seed && !seed.raw.nil?`, and
`JSON::Any(0)`/`false`/`""` are truthy Crystal objects, so it seeded the
RNG with them and returned the same deterministic permutation on every
run while real ansible printed a different permutation each run.

## Why the transcript asserts, not pins, the permutation

The permutations themselves are volatile by definition - two real ansible
runs of `{{ list | shuffle(0) }}` already disagree - so the playbook
asserts the property instead of pinning one draw: each falsy seed must
produce two DIFFERENT permutations (a 1/12! collision, the same
statistical guarantee real ansible gives), and the truthy-seed control
line (`shuffle(1) == shuffle(1)`) must stay EQUAL so a fix that made
every seed unseeded would fail too. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6, minus one line
of controller-machine noise the capture picked up on stderr (a
`CryptographyDeprecationWarning` from this box's python cryptography
library, imported by ansible's ssh plugin) - not ansible output, and
not produced by krikri on replay either.