# 2274 - sbaerlocher.qemu-guest-agent / arillso.repositories

Issue: https://github.com/weirdbricks/krikri/issues/2274
Role: `sbaerlocher.qemu-guest-agent` (ubuntu), round `logs___1796291585`

## What diverged

`arillso.repositories`' `tasks/distribution/Ubuntu.yml` loops
`{{ repositories['ubuntu'] }}` - a defaults container whose three `repo:`
leaves each read `ansible_distribution_release` - with
`when: repositories['ubuntu'] | default(false)`. The clause is a list, so
every item fails the strict-boolean check.

Real ansible-core 2.21.6 prints ONE INJECT_FACTS_AS_VARS block for the whole
transcript: the loop source's templating renders the container once, and the
per-item truthiness probe that follows re-reads the same operation's first
leaf (`defaults/main.yml:27:13`).

krikri printed THREE - one per leaf (`27:13`, `30:13`, `33:13`). The
include's warnings are held back until its verdict is known, and that
deferred path skipped the "one block per templating operation" record, so
each held-back read replayed its own block. The record is now claimed at
replay time, which keeps a dropped scope from spending it (issue #990) while
collapsing one operation's reads to its first block.

## Fixture

`playbook.yml` runs the role trimmed to the failing task plus the verbatim
`defaults/main.yml` it reads. `subtasks/apt.yml` ships verbatim too; the
`when:` fails before the include loads it.

## Host independence (issue #2951)

`library/pin_distro_facts.py` pins the distro facts the case reads, as injected
module facts, so the transcript does not depend on the recording host.
