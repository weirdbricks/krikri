# #2757 - with_<lookup> loop sources run one lookup per term

- Issue: https://github.com/weirdbricks/krikri/issues/2757
- Lookups: `community.general.cartesian` (`with_cartesian:`),
  `community.general.flattened` (`with_flattened:`)
- Class: behaviour (wrong loop items and wrong item count)

## What diverged

A legacy `with_<lookup>:` keyword is ONE lookup call over ALL of its terms
(`loop: "{{ query('<lookup>', term1, term2, ...) }}"`). krikri's generic
resolver instead evaluated `query('<lookup>', term)` once per term and
concatenated the answers, which only agrees for plugins whose result does not
depend on the whole term set:

```
 real: (item=[1, 'a']) [1, 'b'] [2, 'a'] [2, 'b']   krikri: (item=[1]) [2] ['a'] ['b']
 real: (item=1) 2 3                                 krikri: (item=[1, 2]) ([3] as text)
```

`query('cartesian', ...)` / `query('flattened', ...)` were already correct;
only the `with_` keyword path was wrong. `with_flattened:` does not ride the
generic resolver (it has a dedicated one), but that resolver kept each source
as its serialized YAML text, so a literal nested list became the string
`"[1, 2]"` instead of a list for the lookup to recurse into.

The same one-call rule also fixes `with_random_choice:`, whose plugin returns
one element picked from the whole term set (krikri sampled once per term).

## Fixture

The issue's own repro, run against localhost. `cartesian.py`,
`flattened.py` and their private `plugin_utils/_lookup.py` are vendored from
community.general 14.1.0 under the playbook-adjacent
`collections/ansible_collections/community/general/` tree, so real
ansible-core 2.21.6 resolves the bare `with_cartesian:`/`with_flattened:`
spellings without any collection installed on the machine. `expected.out` is
real ansible-core 2.21.6.
