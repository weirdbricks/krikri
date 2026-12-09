# maxrainer.network_reporting: cli_parse refused at the included file's load

- issue: https://github.com/weirdbricks/krikri/issues/2497
- role: maxrainer.network_reporting (galaxy v0.1.0)
- round dir: `logs___1796838774/maxrainer_network_reporting` (round round29947323, krikri 0.9.3588 at commit df41d7477965)
- phase: cold and warm, from the third `include_tasks` on
- task pinned here: `tasks/inventories.yml`:5, "parse inventory", the first
  task of the block real refused to load

## What diverged

Real ansible-playbook refused the whole run at the point it LOADED the
included file - exit 4, one `[ERROR]: couldn't resolve module/action
'ansible.netcommon.cli_parse'` block carrying the included task's Origin, no
`included:` line, no PLAY RECAP. krikri printed `included: .../inventories.yml
for testhost` and ran the block, which then failed on its own
`when: ansible_network_os == 'ios' or ansible_network_os == 'nxos'` (undefined
on this host): task failed, recap, exit 2.

The module name is the whole story. `ansible.netcommon` is one of the
legacy-core collections krikri resolves unconditionally (ansible-core's own
runtime data binds their names into builtin resolution), and the pinned
netcommon 8.1.0 moved `cli_parse` to ansible.utils: that release ships no
`plugins/modules/cli_parse.py`, no `plugins/action/cli_parse.py`, and its
`meta/runtime.yml` carries no redirect for the name. Real's loader therefore
finds nothing for the task and refuses the playbook load - the same
definitive-miss shape as #1986/#2476, except no file tree exists to show it,
so the pinned release was probed for the name instead
(`CollectionIndex::PINNED_RELEASE_ABSENT_NAMES`).

The role does declare `collections: [cisco.nxos, cisco.ios,
ansible.netcommon]` in `meta/main.yml`, but it was installed at netcommon
8.1.0 on both engines (krikri's pinned snapshot), so the divergence is not an
install difference: real refuses with that exact release present.

## The case

The role's `tasks/`, `defaults/` and `vars/` verbatim, run from the role's own
site.yml (the round's `target` inventory host replaced by the corpus `[local]`
one). The first two `include_tasks` are gated on `rp_output != 'html'` and the
role's default is `html`, so both skip exactly as they did in the round; the
third, ungated `include_tasks: inventories.yml`, is where real refuses. Nothing
of the block executes: the transcript is the two skips plus the refusal block,
captured with `bin/krikri-capture-case` from ansible-core 2.21.6.
