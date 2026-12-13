# 2117 - bodsch.snapd: a set_fact list the role's filter rebuilds from a fact

- Issue: https://github.com/weirdbricks/krikri/issues/2117
- Role: `bodsch.snapd` 1.4.0 (ubuntu), round `round29934499`
- Evidence: `logs___1796067942/bodsch_snapd/compare_check.diff`, block 19
- Class: check-mode output (krikri printed five extra INJECT_FACTS_AS_VARS
  blocks in the PLAY RECAP area)

**What diverged.** `tasks/main.yml`'s purge block stores
`snap_mounts: "{{ ansible_mounts | snap_mounts }}"`, where `snap_mounts` is the
role's own `filter_plugins/snap_mounts.py` filter: it walks the fact's list of
mount dicts and returns a NEW list of `/var/snap...` path strings. Real ansible
tags the fact VALUE it injects, but that tag rides the injected list object,
whose inner dicts are untagged - the filter builds its result from those
untagged elements, so the stored list carries no tag. Every later read of
`snap_mounts` (the two `loop: - "{{ snap_mounts }}"` sources, their
`when: - snap_mounts | count > 0` clauses, and the loop item's own render) is
therefore silent in real ansible.

krikri treated any stored CONTAINER whose write text named a top-level fact as
still tagged, so it printed one block per read: `main.yml:78:11` and `80:11`
(unmount snap), a `While processing 'item'` block, and `88:11` and `90:11`
(remove snap mountpoint^), five extra blocks in the check-phase PLAY RECAP.

**Fix.** A stored container keeps the tag only where a tagged object actually
reaches it: a name whose stored container already holds a tagged LEAF (issue
#2034's `union(tmpmon)`), or a container LITERAL in the write that embeds a
fact's own tagged value as a leaf. A filter that rebuilds the container from a
fact's own tagless elements drops it, as here.

**Fixture.** `roles/bodsch.snapd/` carries the round role's purge block,
`tasks/main.yml:56-93`, with only the `become: true` on the two mount tasks
dropped so the case runs as a plain local user (the divergence happens while
the tasks' `loop:`/`when:` template, before any module runs). Its
`filter_plugins/snap_mounts.py` is the role's own file verbatim, so the filter
runs in the same role-local shape as the round's run. `flags.txt` adds the
round's `--check`. The transcript was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6.
