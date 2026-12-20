# 3117 - FACTS_MODULES merge + the setup-argument pop warnings

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action + `setup` +
  `community.docker.current_container_facts`
- Class: tier-1 behaviour (which facts a gather collects) + the
  arg-stripping warnings real's display prints

## What diverged

`ansible_facts_modules: [setup, community.docker.current_container_facts]`
with the play's `gather_subset: min` makes real merge BOTH modules' facts
(`module_setup`/`module_container_id` present alongside `hostname`) and
warn `[WARNING]: Not passing subset(['min']) to
community.docker.current_container_facts`. krikri ran setup only and
printed no warning.

## Why

`_get_module_args` pops the setup-specific arguments (gather_subset,
gather_timeout, filter - but NOT fact_path) off every non-setup entry and
warns about the popped values: the subset pop warns unless the value is
'all'/['all']/None and prints the value through Python's `%s` (a string
bare, a list its repr - the play keyword post-validates `gather_subset:
min` to the LIST ['min'], which is why the warning reads `subset(['min'])`).
The pop warnings ride the task result's `warnings` list (real's
DeferredWarningContext captures them for registered results) and print as
`[WARNING]` lines from the result display.

The two-module list also takes real's PARALLEL path by default (the action
defaults `parallel` to True for more than one entry); the outputs merge the
same either way.

## Fixture

Minimal repro (implicit gather, both entries, membership probes - the
container facts' values are host-dependent). `expected.out` captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
