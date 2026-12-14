# #2739 - _meta.hostvars does not invent a host

- Issue: https://github.com/weirdbricks/krikri/issues/2739
- Class: dynamic (script) inventory, `_meta.hostvars` application

**What diverged.** Real's script plugin applies `_meta.hostvars` only to the
hosts it already learned from some group's `hosts` list: it collects those
names while parsing the groups and then reads `data_from_meta.get(host, {})`
for each of them. krikri called `get_or_create_dynamic_host` for every
`_meta.hostvars` key instead, so an entry naming a host no group declares
invented that host and the play then ran on it. The smoke script in the issue
declares only `w1` in group `web` but names both `w1` and `ghost` under
`_meta.hostvars`; krikri ran on `ghost` too, real silently ignored it.

**Fixture.** The issue's `d.sh`, using the full `{"hosts": [...]}` group form
rather than the bare-list form so the transcript does not also carry real's
deprecation warning about list-to-dict group conversion. `flags.txt` adds
`-i d.sh` after the harness's `-i localhost,`; the play runs on `localhost`
and reports group membership plus `w1`'s own `a` var. `expected.out` was
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`;
`env.txt` silences this capture machine's own cryptography deprecation
warning, which krikri cannot emit (see the corpus README).

**Root cause.** `InventoryParser.parse_dynamic`'s `_meta.hostvars` loop used
`get_or_create_dynamic_host` for every key, instead of looking the host up and
applying the vars only when a group already added it.
