# #2523 - adfinis.pkg_mirror: duplicate leaf text in a whole-container read pins the wrong Origin

- Issue: https://github.com/weirdbricks/krikri/issues/2523
- Role: `adfinis.pkg_mirror` (ubuntu, round round29949121)
- Class: output gap (INJECT_FACTS_AS_VARS warning origin; PLAY RECAP bytes)

**What diverged.** The role's `tasks/configuration.yml` "Configure apt
repository" task loops over `pkg_mirror_url_list`, a role default that aliases
the list `vars/Debian.yml` declares. Two of that list's items carry the SAME
`url:` template text (`https://pkg.adfinis-on-exoscale.ch/{{ ansible_distribution
| lower }}/` on lines 14 and 26), and each item's `suite:` reads
`ansible_distribution_release`. Real ansible pinned the one
INJECT_FACTS_AS_VARS block of that templating operation at the first item's
`url:` (`vars/Debian.yml:14:10`); krikri pinned it at the later
`suite:` (`vars/Debian.yml:15:12`), so the Origin line, the excerpt and the
caret column all differed - the round's `PLAY RECAP bytes differ (2644 B
ansible, 2685 B krikri)` in both phases.

**Why.** Real tags each fact VALUE with the shared deprecate tag and its
per-operation audit context keeps only the FIRST access, so finalizing the
whole container reports the earliest leaf that reads a fact. krikri renders
the same leaves in declaration order but attributes each read to its own leaf
by TEXT; a text held by two leaves is ambiguous, so the first item's `url:`
read was dropped as unplaceable and the operation's single block went to the
next fact-naming leaf krikri could place - the `suite:` below it.

**Fix.** `VarSubstitutor#fact_read_origin`'s nested-leaf branch falls back to
`whole_container_first_leaf_components`, which under a whole-value read (no
narrowed access recorded: `ExpressionReadPaths.narrowed_read_paths` answers
nil) picks the FIRST leaf naming the fact - the access real records first. A
narrowed access keeps the silence, since only the reached member runs there
and a text shared with an unreached sibling cannot pick between them.

**Corpus fit.** `playbook.yml` runs the role; `roles/adfinis.pkg_mirror` keeps
`vars/Debian.yml` and `defaults/main.yml` verbatim and the failing task's lines
3-16 of `tasks/configuration.yml` untouched. Two adaptations only: the module
is `ansible.builtin.set_fact` (it takes arbitrary argument keys, so every
argument stays verbatim) because `deb822_repository` needs python3-debian and
writes `/etc/apt`, and the role's `installation.yml` import is dropped because
it installs packages. The trigger is the loop source's own templating, which
runs before the module either way.

    bin/krikri-capture-case test/fixtures/divergence/2523-duplicate-leaf-container-origin

`expected.out` is real ansible-core 2.21.6's transcript. Before the fix krikri
printed `<WORK>/roles/adfinis.pkg_mirror/vars/Debian.yml:15:12` (the first
item's `suite:`); real and the fixed engine print `...:14:10` (its `url:`).

## Host independence (issue #2951)

`library/pin_distro_facts.py` pins the distro facts the case reads, as injected
module facts, so the transcript does not depend on the recording host.
