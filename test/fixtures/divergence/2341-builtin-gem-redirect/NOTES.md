# #2341 - darkwizard242.serverspec: `ansible.builtin.gem:` skipped instead of run

- Issue: https://github.com/weirdbricks/krikri/issues/2341
- Role: `darkwizard242.serverspec` (rocky, round 1796423394)
- Class: behaviour (the module ran at all where krikri dropped the task)

**What diverged.** The role's `EL Family | Installing {{ serverspec_app }}`
task spells the gem module `ansible.builtin.gem:`. Real ansible resolves
that spelling, runs community.general's gem module and fails the task
(`failed=1`, exit 2 - on the round's rocky host because ruby's development
headers were missing). krikri reported `skipping: [testhost]` plus
`Task '...' uses unimplemented plugin: ansible.builtin.gem`, leaving
`failed=0 skipped=3` and exiting 4.

**Why.** gem has never lived in ansible-core; ansible-core's own
ansible_builtin_runtime.yml redirects `gem` onto community.general.gem, and
real's loader chases that hop. krikri implements the module as
`community.general.gem` but only reimplemented each such hop as a
hand-copied `MODULE_ALIASES` pair, so any module nobody had written a pair
for - gem here - resolved to nothing and took the unavailable-module skip
path. The fix follows the baked ansible_builtin_runtime.yml redirect table
once in `PlaybookParser.resolve_module_name`, replacing the per-module
pairs for the same spelling class.

**Fixture.** The role's task verbatim (the EL Family branch, whose vars all
come from the role's defaults), with `gather_facts` off and localhost as
the target. `executable:` is pinned to `/nonexistent/gem` so the module
fails on its own first command, `<gem> --version`, rather than really
installing serverspec: the round's failure was the target's missing ruby
development headers, which no scratch replay reproduces, while this pins
the same observable outcome - the module ran and failed the task - with no
network access and no host mutation.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
