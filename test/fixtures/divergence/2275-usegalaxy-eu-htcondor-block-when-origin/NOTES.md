# 2275 - usegalaxy_eu.htcondor: block `when:` origin pinned at the child's own clause

- Issue: https://github.com/weirdbricks/krikri/issues/2275
- Role: `usegalaxy_eu.htcondor` (2.2.0, ubuntu), round round29938237, krikri
  0.9.3420 (debug) at 68514b5186b1.

## What diverged

The role's `tasks/latest.yml` runs a version probe with `ignore_errors: true`,
then wraps a nested task in a `block:` whose own `when:
condor_installed_version.stdout` tests the probe's registered (empty) str.
The child task carries its own `when:` as well. The strict conditional check
fails on the BLOCK's clause - ansible evaluates a block's `when:` on each
child before the child's own clauses - so real pins every record at the
block's `when:` value token (`latest.yml:27:9` in the round, `playbook.yml`
26:13 here: `condor_installed_version.stdout`).

krikri evaluated the same clause (both printed the same `str` type and the
same value origin) but pinned the chain's records at the CHILD's `when:`
token instead (`latest.yml:25:13`): the position lookup scans forward from
the child's own `name:` line, which can never reach a clause sitting above
the child, and the child's own `when:` line was taken in its place.

## Fix

`Executor#block_inherited_clause_origin` (the block records each handed-down
clause's own position when it pushes the chain onto its children) is now
consulted first by both `when_token_position` and
`conditional_cause_position`, so a clause inherited from the enclosing
`block:` reports the block's token - the position real uses and the one the
compound-clause shape of issue #2198 already needed.

## Corpus fit

`playbook.yml` is the role's three failing tasks copied verbatim from
`tasks/latest.yml` (the version probe, the `set_fact`, and the block), with
the role default `condor_minimal_version: 10.2.0` inlined and the
intervening debug task dropped. `/usr/bin/condor_version` is absent here, so
the probe's registered stdout is the same empty str the round produced.

`expected.out` is a capture of that playbook from real ansible-core 2.21.6.
