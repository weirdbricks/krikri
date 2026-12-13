# #2623 - locale_gen: Ansible's list coercion keeps a name's text verbatim

- Issue: https://github.com/weirdbricks/krikri/issues/2623
- Rows: `kpg___1796145656` (check mode, `check-mode:d1557ebab536`, issue
  #2168) and `kpg___1795185075` / its `-check` sibling (`81f4a186188e`, issue
  #1656)
- Class: behaviour - the `name` list the module reports back, and the failure
  message built from it

## What the rows actually said

Neither row reproduces as a locale_gen divergence, and neither can: the kpg
reference containers install the `locales` package, whose stock
`/etc/locale.gen` lists every `/usr/share/i18n/SUPPORTED` entry as a commented
line, and the generator only ever emits either a list of hallucinated names
(which fail the availability check before anything is written) or such a list
plus a typo'd option.

- `81f4a186188e` (#1656) recorded real ansible's `output` carrying
  `"diff": {}` where krikri's had no `diff` key - the `--diff` payload
  community.general's ModuleHelper merges into `output` but not into `vars`.
  That is fixed (commit 276149ff4) and current `main` matches real byte for
  byte, `"diff": {}` inside `output` and absent from `vars`.
- `check-mode:d1557ebab536` (#2168) is the kpg check-mode oracle's own
  signature: the identical hash is filed against `lvg`, `kernel_blacklist`,
  `git_config` and `gather_facts` rows in `kpg_playbook`, i.e. a mutation both
  engines make identically under `--check`, not a locale_gen difference
  (closed on that basis; tracked in weirdbricks/krikri-role-tester#37).
  Live A/B of check-mode locale_gen shapes on ansible-core 2.21.6: identical
  stdout, stderr and recap.

## What diverged on current main

Reviewing the module itself (the issue's actual request) found two genuine
differences, both in `plugins/locale_gen.cr`'s reimplementation of what the
module receives and how it finishes. This case pins the first one.

**`name` was parsed like a hand-written list.** kpg's playbooks always pass a
YAML list, so this never showed up in a round, but the module accepts a plain
string too (pre-9.3.0 form) and Ansible's `check_type_list` splits it on `,`
*without trimming* and keeps empty members. krikri stripped every member and
dropped empty ones, so it reported - and failed with - a different list:

```
name: "oumeix, gbiuzp"   real: ["oumeix", " gbiuzp"]   krikri: ["oumeix", "gbiuzp"]
name: "oumeix,"          real: ["oumeix", ""]          krikri: ["oumeix"]
name: ""                 real: [""]  (fails: not available)   krikri: [] (ok)
name: ","                real: ["", ""] (fails)              krikri: [] (ok)
```

The empty-name cases are the loudest: real fails the task with
`The following locales you have entered are not available on your system: `
and krikri reported an unchanged success.

Two further divergences found in the same review need a root host and are
scheduled for a real-host round in `live/cases.txt` (`2623`): the `changed`
verdict for an apply that runs but cannot reach the requested state (its
decision logic pinned in-process by `test/unit/locale_gen_command_test.cr`),
and the deprecated ubuntu_legacy mechanism's `deprecations` result field and
console block.

## What this case pins

The round's own task (`Locale_gen #0.0`, module arguments verbatim from
`000000-multi-locale_gen-happy.yml`) plus the string spellings real's coercion
treats differently: `"oumeix, gbiuzp"`, `"oumeix,"`, `""`, `","` and a list
whose second member carries a leading space. Every name is unavailable on any
host, so the module fails the availability check and nothing is written or
generated.

**Host requirement.** locale_gen picks its mechanism from `/etc/locale.gen` /
`/var/lib/locales/supported.d` before it looks at any name: without the
`locales` package both engines fail the `Is the package "locales" installed?`
check instead and this transcript cannot match. The replay `it`
skips on such a host, and `envcoll/` pins the recorded release
(community.general 12.5.0, the one `data/argspecs.json` and the plugin port
target - 13.x drops the ubuntu_legacy mechanism).

**Still divergent, not covered here:** `name: ["oumeix,gbiuzp"]` - one list
member containing a comma. krikri's parser carries a scalar-only YAML list to
the plugin as comma-joined text, so the member is indistinguishable from two
members (real reports `["oumeix,gbiuzp"]`, krikri `["oumeix", "gbiuzp"]`).
That is the parser's generic list wire, not locale_gen's own logic, and the
same class the `docker_container` / `command: argv:` JSON-wire exceptions
exist for; it needs its own change there.
