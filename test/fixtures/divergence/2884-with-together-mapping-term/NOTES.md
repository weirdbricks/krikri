# #2884 - a with_together:/with_nested: mapping term iterates its keys

- Issue: https://github.com/weirdbricks/krikri/issues/2884
- Role: `fourforbusiness.mysql-prepare-db` (round29955137, ubuntu, cold and
  warm)
- Modules: `ansible.builtin.stat`, `ansible.builtin.copy`
- Class: output gap (the skipped loop item's own rendering differs)

**What diverged.** The role ships `mysql_import_dumps: { }` and
`mysql_additional_scripts: { }` as defaults, so its dump-file tasks loop over
one EMPTY MAPPING. Real ansible iterates a mapping term by its keys, and an
empty mapping has none, so `itertools.zip_longest` pads that column with None
and the task prints

```
skipping: [testhost] => (item=[None, {...skipped result...}])
```

krikri treated the mapping itself as one opaque loop element and printed
`item=[{}, {...}]` instead (337 vs 335 bytes per task line).

**Why.** `LoopResolver.source_term_elements` handled a list term and a string
term but passed any other value through as a single element. Python iterates a
dict's keys, so a mapping term - empty or not - contributes one element per
key: live-verified against ansible-core 2.21.6, `with_together: [{p: 1, q: 2},
[x]]` yields `['p', 'x']` then `['q', None]`, and `with_nested: [{p: 1, q:
2}, [x]]` yields `['p', 'x']` then `['q', 'x']`. An empty mapping contributes
no elements at all. The source-level split now lives in
`LoopResolver.source_terms` (a list source is its own term list, everything
else is ONE term), so a mapping source is one term whose keys are its elements.

**Fixture.** The two role tasks and vars are verbatim; both skip, so nothing
is written. `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
