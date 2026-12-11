# #2641 - kpg snap: an unsupported parameter is silently accepted

- Issue: https://github.com/weirdbricks/krikri/issues/2641
- Rows: `kpg___1795385757` (`state:8d93be4e8ead`, issue #1699) and its
  `-check` sibling (`check-mode:cb2f861bfb07`, issue #1702)
- Class: behaviour / structured output - a snap task real ansible fails at
  argument-spec validation krikri ran (and reported `ok`)

**What the rows actually said.** Both are kpg rows whose `module` column is
the playbook's LEAD module (`Snap #23.0` / `Snap #15.0` are the first tasks of
`000023-multi-snap-chaos.yml` and `000015-multi-snap-chaos.yml`), so they never
implicated the snap task itself. The diffs #1699 and #1702 recorded are a
`port removed|added /proc/net/udp 00000000:<ephemeral>` line - the kpg state
oracle's transient-UDP-socket noise, documented in KNOWN_MISSING.md ("The kpg
state oracle's `#ports` section sees the guest's own transient UDP sockets"),
where a real-ansible control run reproduces the same class of line. Neither
row is a snap divergence, and neither reproduces as one: reviewing the module
found this separate, current bug instead.

**What diverged on current main.** `data/argspecs.json` lost its
`community.general.snap` entry. Commit 812997cb6 ("Remove twelve
narrowly-scoped module ports", issue #1753) regenerated the table without the
port, and 2c2cef037 (issue #1775) restored `plugins/snap.cr`, the registry
entries and the unit test but not the spec entry. The argspec table is
compile-time embedded (`ARGSPECS_JSON = read_file(...)`) and drives every
controller-side check, so with the entry gone a snap task reached the plugin
with its arguments unvalidated:

```
- name: 'Snap #23.0'
  community.general.snap:
    channel: pbnnaf
    name: core20
    clasisc: "false"
```

real (community.general 12.5.0, the pinned snapshot):

```
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Unsupported parameters for (community.general.snap) module: clasisc. Supported parameters include: channel, classic, dangerous, name, options, state."}
```

krikri on main before the fix: `ok: [localhost]` - the typo was dropped and
the module proceeded to look for the `snap` binary. The same gap swallowed
wrong-typed booleans (`dangerous: zovlmt`, the round's other chaos mutation,
which real rejects with `argument 'dangerous' is of type str and we were
unable to convert to bool: ...`).

**Why the round did not show it.** At the round's commit
(bfc079e13227, 2026-11-22) `data/argspecs.json` still carried the entry (166
modules, `community.general.snap` among them), so the round's snap task failed
identically on both engines - which is exactly why its row is `state`, not
`output`. The regression is 2026-11-24's removal/re-add pair.

**Fixture.** Two snap tasks from that round's generated playbooks, arguments
and names verbatim (see `playbook.yml` for the two dropped generator
keywords). Both fail before any snap binary is needed, so no shim is shipped.

The round's `dangerous: zovlmt` half is deliberately NOT in the case: its
message ends with convert_bool.py's `Valid booleans include: ...` list, which
real builds by iterating a `frozenset` and so reorders per module process
(`PYTHONHASHSEED`). Two real runs of the same task disagree there, so no
`expected.out` can pin it; `Krikri::PluginHelpers::BoolConversion` keeps one
of real's orders for that reason (see its own comment). The membership is
identical - only the order moves - and the restored spec entry is what makes
krikri produce the same message at all.

`env.txt` pins `ANSIBLE_COLLECTIONS_PATH=envcoll`: `data/argspecs.json` is a
captured collection snapshot (community.general 12.5.0, see KNOWN_MISSING.md's
argument-spec section), and the `Supported parameters include:` list comes
straight out of that spec, so the case ships the 12.5.0 module beside it. The
box's ansible package bundles 13.5.1, whose snap module adds `devmode` and
`revision`, and recording against that would pin a list krikri's snapshot can
never print. Same pattern as 2414's containers.podman 1.17.0 `envcoll`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Fix.** `community.general.snap` is back in `data/argspecs.json`, byte-for-byte
the entry the table carried before 812997cb6 (re-captured with
`scripts/gen_argspecs.py --skip-probe` from community.general 12.5.0, and
identical to the pre-removal entry).
