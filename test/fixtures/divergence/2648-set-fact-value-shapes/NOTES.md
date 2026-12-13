# #2648 - set_fact: multi-node template values and task-arg key order

- Issue: https://github.com/weirdbricks/krikri/issues/2648
- Playbook: `000014-multi-set_fact-chaos.yml` (krikri-playbook-generator,
  round `kpg___1794623582` and its `-check` sibling, signature
  `kpg-c6598f08caa8`) - the two divergent rows the issue was filed from
- Class: set_fact value typing + args iteration order

**The row that filed this was misattributed.** The playbook's lead module is
`set_fact`, so `kpg_playbook.module` says `set_fact`, but the diff in both
rows is its `Set_stats #14.1` task (`data: lfsusj`):
`The 'data' option needs to be a dictionary/hash` (real) vs
`data must be a dictionary of stat name -> value` (krikri). The `Set_fact
#14.0` task is `ok:` on both engines in the recorded transcript, and
`triage_group` files the same signature as both `kpg:set_fact` (#1241) and
`kpg:set_stats` (#1242); both issues were fixed on 2026-11-14
(`5411fc465`, `4b5737581`) and the task now reproduces byte-identically, as
the first play of this case pins.

**Still divergent on current main** (found by the review this issue asked
for, live-verified against ansible-core 2.21.6):

1. **A multi-node `{{ }}` template value keeps no type.** Ansible's native
   typing only keeps an expression's own type when the value's whole parsed
   AST is one output node; two or more nodes render TEXT and the fact is a
   str. krikri's legacy string-shape coercion in the set_fact plugin
   re-inferred a type from the joined text, so `"{{ 1 }}{{ 2 }}"` stored the
   int 12 (real: `"12"`), `"{{ '{' }}{{ '}' }}"` a dict (real: `"{}"`),
   `"{{ 1.5 }}{{ 2 }}"` the float 1.52 (real: `"1.52"`) and `" {{ 12 }} "`
   the int 12 (real: `" 12 "` - the surrounding whitespace is a second
   template node). `"{{ 12 }}"`, one span, is the int 12 on both. Same class
   as #1686, which fixed it for block-tag output only.

2. **Fact names are walked alphabetically, not in YAML order.**
   ansible-core 2.21.6 builds every action plugin's args dict from
   `ChainTemplar#as_dict`, whose `keys()` is `sorted(set(...))`
   (`_internal/_templating/_chain_templar.py`), and set_fact iterates
   `self._task.args.items()`. Two observable consequences: with several
   invalid fact names the failure names the first one by NAME (`'aa a'`
   here, not the YAML-first `'zz z'`), and the `ansible_facts` dict a
   `register:` hands back carries its keys sorted - `keys=["Alpha_2648",
   "beta_2648", "zeta_2648"]` for the YAML order zeta/Alpha/beta.

The first play is the round's `000014-multi-set_fact-chaos.yml` verbatim
(failing `set_stats` task included), so the row the issue was filed from
stays pinned; the second play is the two shapes above plus the empty-args
error. `expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Not covered here, still divergent** (needs its own issue): a non-string fact
key loses its YAML type across krikri's strings-only param wire, so
`set_fact: {1: 2}` reports `Invalid variable name '1'.` where real reports
`Invalid variable name '1' of type 'int'.` (and the bool/None key variants,
whose cause segment has no Origin). The generator only ever writes string
keys, so no round can reach it.
