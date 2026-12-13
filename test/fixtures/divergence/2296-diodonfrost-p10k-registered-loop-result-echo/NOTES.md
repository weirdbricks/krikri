# #2296 - diodonfrost.p10k: a registered loop result keeps the loop item's deprecate tag

- Issue: https://github.com/weirdbricks/krikri/issues/2296
- Role: `diodonfrost.p10k` (ubuntu, round round29938977)
- Class: output gap - one `[DEPRECATION WARNING]` block ansible prints and
  krikri did not, in both the cold and warm phase.

**What diverged.** The PLAY RECAP block differed by exactly one warning
(2482 B ansible, 1942 B krikri): ansible printed a second
`INJECT_FACTS_AS_VARS` block, Origin'd at the role's
`loop: "{{ p10k_users_register.results }}"` value token
(`tasks/p10k-install.yml:32:9`), which krikri never emitted.

```
ansible: [DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is ...
         Origin: <WORK>/roles/diodonfrost.p10k/tasks/p10k-install.yml:32:9
krikri:  (that block missing)
```

**Why.** The role's `p10k_users` default is
`["{{ ansible_user_id }}"]`, so the `Get users information` task's loop item
IS the deprecated fact's own value - ansible tags the value, not the name.
`user:` echoes that item back into each per-item result under `item`, so the
registered `p10k_users_register.results[0].item` still carries the deprecate
tag. Templating the next task's loop source renders the aggregate, which walks
that tagged member - a managed access that trips the block again, Origin'd at
the value being templated. krikri resolved the stored JSON without any tag
knowledge, so the block vanished.

Only the container-RENDERING reads trip it: a filter that consumes the
aggregate without walking it stays silent (`{{ r.results | length }}` prints
nothing, while `{{ r.results }}` and `{{ r.results[0].item }}` print the
block) - live-verified against 2.21.6.

**Fixture.** The role's `Get users information` (`p10k-install.yml:21`) and
`Extract only 'name', 'home' and 'group' fields from users information`
(`p10k-install.yml:32`) tasks verbatim, with the role's own `p10k_users`
default inlined and the play targeting localhost. The `user:` task only states
the current user as present, so the case changes nothing. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
