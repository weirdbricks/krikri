# buluma.debug: Show vars

- issue: https://github.com/weirdbricks/krikri/issues/2284
- role: buluma.debug
- round dir: `krikri-role-tester/logs___1796311735/buluma_debug`
- phase: cold and warm (block 6)
- task: Show vars (`roles/buluma.debug/tasks/main.yml:15-17`), which is
  `ansible.builtin.debug: var: vars`
- divergence: bytes differ (922629 B ansible, 414238 B krikri)

## What diverged

The role dumps the whole `vars` dict. Two things were wrong in it.

**The dict holds itself one level deep.** ansible-core 2.21.6 exposes `vars`
inside that dict - `'vars' in vars` and `vars['vars'] is defined` are both
true, `vars['vars']['vars'] is defined` is not - and the nested copy holds
one key fewer than the outer dict (the copy is taken before the key itself
goes in). That nested copy is a second rendering of the entire scope, which
is why real's transcript was more than twice krikri's: krikri built the dict
without the self key.

**Three keys were missing entirely**: `ansible_collection_name` (null on a
task inside a role that is not part of a collection),
`ansible_config_file` (null when no ansible.cfg is in play) and
`ansible_dependent_role_names` (empty for a static role). `roles/show_vars`
is the role's `var: vars` task narrowed to those three keys, since the whole
dict cannot be pinned: every value in it is the run's own gathered facts,
environment, packages and IP addresses (same reasoning as 1569's
`ansible_facts['env']` case). `playbook.yml`'s own task pins the dict's
*shape* - the three membership/depth answers, identical on any host.

## Scope

The same transcript still shows other `vars` keys krikri does not synthesize
(`ansible_flags`, `ansible_locally_reachable_ips`, `ansible_play_role_names`,
`ansible_role_names`, `role_names`, `role_uuid`, `ansible_playbook_python`),
plus keys it synthesizes where real does not (`ansible_host`,
`ansible_python_interpreter`, `ansible_search_path`,
`ansible_parent_role_names`, `ansible_distribution_minor_version`). Those
are separate per-key gaps, not what this issue is about, and they are not
pinned here.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `inventory.ini` pins the interpreter on the
`[local]` host, the only spelling both engines read alike.
