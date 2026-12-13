# #2380 - sig-ansible.tomcat: a check-mode loop result's missing attribute in selectattr

- Issue: https://github.com/weirdbricks/krikri/issues/2380
- Role: `sig-ansible.tomcat` (rocky, round `round29941707`)
- Class: check-mode output gap (the failing task's error text)

## What diverged

`tasks/zip_install_fetch_hash_items.yml` fetches the zip's `md5`/`sha512` sidecar
files with a looped `uri:` and then picks the successful fetch out of the
registered results:

```yaml
tomcat__hash_fetch_res: "{{ tomcat__hash_fetch_res.results | selectattr('status', 'eq', 200) | first }}"
```

`uri` is a module that does not support check mode, so under `--check` the loop
registers *skipped* results, which carry `changed`/`skipped`/`msg` and no
`status` at all. Real ansible-core 2.21.6 resolves the absent attribute to its
strict undefined MARKER, and the `eq` test consuming it fails the task naming
the miss:

```
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'tomcat__hash_fetch_res': object of type 'dict' has no attribute 'status'
```

krikri only failed further down the chain, where `first` found an empty
selection:

```
... Error while resolving value for 'tomcat__hash_fetch_res': No first item, sequence was empty.
```

## Why

krikri resolves an item-attribute path in two places, and both answered a miss
with a *plain* undefined, losing the marker's hint and its strictness:

- the hand-rolled chain engine (`selectattr_matches?`/`map(attribute=)` in
  `src/krikri/filters/`), whose JSON pipeline reported nothing at all, so the
  shared strict-undefined probe never re-checked the span;
- the jinja engine's `selectattr`/`rejectattr`/`map` (`src/krikri/krikri_jinja_filters.cr`);
  krikri's overrides only intercepted dotted and all-digit attributes and
  handed `context.undefined` for the rest.

Both now resolve a missing segment to the annotated undefined the direct
`item.attr` read already produced (`context.missing_attribute`), and the
hand-rolled engine notes the miss on the shared signal counter so the strict
probe owns the wording. `defined`/`undefined` and map's `default=` still
tolerate the miss, as real does.

## What this case pins

The role's own `tasks/zip_install_fetch_hash_items.yml` verbatim, imported from a
play that supplies `tomcat_zip_url` and runs `--check` (`flags.txt`): the
looped `uri:` is skipped without touching the network, and the `set_fact` fails
with real's full three-link finalization chain, origins included.
`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core
2.21.6.
