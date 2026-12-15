# 2897 - setup rejects an empty gather_subset token

- Issue: https://github.com/weirdbricks/krikri/issues/2897
- Playbook: the issue's repro (`setup: {gather_subset: ""}`), plus the `[""]`
  and `"network,"` spellings of the same empty token from its coercion matrix.

## What diverged

`setup`'s argument spec types `gather_subset` as `list` / `elements: str`, and
`check_type_list` is Python's plain `value.split(",")` - it KEEPS empty fields.
`get_collector_names` then sees `subset_id == ''`, which is neither `min`/`all`
nor `!`-prefixed, so it is not in `valid_subsets` and raises
`TypeError("Bad subset '' given to Ansible. ...")`. Real therefore hard-fails
the task for `gather_subset: ""`, `[""]`, `","` and `"network,"`.

krikri dropped the empty field before validation (`split(',')` plus an explicit
`.reject(&.empty?)` in the fact module, and the same drop for the play keyword
in the parser), so the token list came out empty and `gather_facts` read that
as Ansible's "all" default: `ok: [localhost]`, recap `ok=1` where real has
`failed=1`. The knock-on was visible in the registered result - a later
pre-discovery failure kept no `ansible_facts.discovered_interpreter_python`,
because this gather had already succeeded.

## What this case pins

Three spellings of the empty token in one play, each failing the fact module
with `Bad subset ''` and registered with real's failed-module payload
(`changed`/`failed`/`msg` plus the always-present `exception`), so both the
transcript and the registered results are compared. The inventory pins the
interpreter so no discovery warning (whose text carries the discovered path)
enters the transcript. `expected.out` is real ansible-playbook 2.21.6's, via
`bin/krikri-capture-case`.
