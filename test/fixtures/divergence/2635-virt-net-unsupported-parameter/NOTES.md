# #2635 - kpg virt_net: an unsupported parameter is silently accepted

- Issue: https://github.com/weirdbricks/krikri/issues/2635
- Rows: `kpg___1795419334` (`state:7e3f66c525a2`, filed as issue #1711) and its
  `-check` sibling (`check-mode:17cb9ee6f864`, filed as issue #1720)
- Class: behaviour / structured output - a virt_net task real ansible fails at
  argument-spec validation krikri ran unvalidated

**What the rows actually said.** `kpg_playbook` holds 33 `virt_net` rows and
these two are the only divergent ones - the 6.1% share the issue quotes - and
both were already closed on 2026-11-23 as not reproducible:

- `state:7e3f66c525a2` is a **state** row for
  `000009-multi-virt_net-chaos.yml`: the two engines' printed output matched
  and their hosts' state did not. Issue #1711's closure comment records the
  differing line as a transient wildcard-bound UDP socket from the guest's own
  boot services (the kpg state oracle's `#ports` noise, KNOWN_MISSING.md); no
  playbook task opens one.
- `check-mode:17cb9ee6f864` is a **check-mode** row for
  `000032-multi-virt_net-chaos.yml`, whose every task fails identically on the
  play's `any_errors_fatal: kpg-maybe`, so the virt_net task never ran on
  either engine. Re-verified here on current main: real and krikri print
  byte-identical stdout/stderr for that play-level shape,
  `[ERROR]: Task failed: Error processing keyword 'any_errors_fatal': The
  value 'kpg-maybe' could not be converted to 'bool'.`, recap `ok=1
  ignored=1`, exit 0 on both.

Both playbooks quote their virt_net task verbatim in the two issues, and the
kpg `module` column is the playbook's LEAD module, so neither row ever proved
which task differed. Nothing in either row reproduces as a virt_net
divergence today.

**What diverged on current main.** Reviewing the port against the pinned
community.libvirt 2.0.0 `virt_net.py` (plus a hand-written A/B: real
ansible-core 2.21.6 driving the module through a stand-in `libvirt` binding
over a JSON state file, krikri driving the same state through a stand-in
`virsh`) found seven current, reproducible divergences:

1. `data/argspecs.json` carried no `virt_net` entry, so **no** argument-spec
   validation happened on the controller:

   ```
   community.libvirt.virt_net:
     command: list_nets
     naem: kpgnet
   ```

   real: `fatal: [localhost]: FAILED! => {"changed": false, "msg":
   "Unsupported parameters for (community.libvirt.virt_net) module: naem.
   Supported parameters include: autostart, command, name, state, uri, xml
   (network)."}` - krikri: `ok: [localhost]`, the typo dropped. The same gap
   swallowed `autostart: fdjidy` (real: `argument 'autostart' is of type str
   and we were unable to convert to bool: ...`; krikri: toggled autostart).
   Root cause: `virt_net` is registered under its BARE name in
   `AVAILABLE_PLUGINS` (community.libvirt is not in
   `MODULE_SEARCH_COLLECTIONS`), and `scripts/gen_argspecs.py` only extracted
   specs for FQCN keys, so the one spelling the table could never carry is the
   one `PlaybookParser.resolve_module_name` resolves every spelling to. Same
   class as #2641's lost snap entry.
2. `command: facts`/`info` registered `"domain": null` and `"macaddress":
   null` for a network whose XML has no `<domain>`/`<mac>` element (and
   `forward_mode` likewise). Real's getters raise `ValueError` and `facts()`
   skips the key, so `when: net.macaddress is defined` answered differently on
   the two engines.
3. `command: info` registered `{"info": {"networks": {...}}}`: real's `info()`
   returns a dict, so `core()` registers it at the TOP level as `{"networks":
   ...}`, and `info()` never takes the `name` argument the way `facts()` does
   (`info: {name: quiet}` listed every network on real, only `quiet` here).
4. `command: facts` with `name:` naming an unknown network answered a full
   "unknown"-valued fact entry where real fails the task with `network X not
   found` (EntryNotFound escaping to `main()`'s except).
5. `state: present` on a missing network registered `{"changed": true}`; real
   replaces its result with `{'changed': True, 'created': name}`. Under
   `--check` the `created` key must NOT appear (define_from_xml exits inside
   the method), and krikri emitted it there and not outside check mode - the
   exact inverse of real.
6. An `autostart:` toggle registered no `msg`; real registers
   `set_autostart()`'s return value (`0`, a native int) outside check mode and
   nothing under `--check`, where the method exits from inside itself.
7. `command: modify` of anything but a `<host/>` entry failed with
   `Plugin execution failed: updating this is not supported yet <xml>` - the
   msg is raised from inside the module's own `modify()`, so real prints it
   bare. Two more, both host-state rather than output: `undefine()`'s
   found-arm has no check-mode gate, so real REALLY undefines a network under
   `--check` (krikri skipped it and left it behind); and its not-found arm
   answers `exit_json(changed=found)`, registering no `undefine` key under
   `--check` where krikri registered `"undefine": null`. Finally,
   `list_nets` is `listNetworks() + listDefinedNetworks()` - every active
   network, then every inactive one - not one flat `net-list --all`.

**Fixture.** Two `virt_net` tasks from that round's `000009-multi-virt_net-
chaos.yml`, arguments and names verbatim: the round's own task (`command:
define` with `naem: kpgnet` and no `name:`) and the same Typo mutation with
the required argument present, plus the round's WrongType class
(`autostart: fdjidy`). The first two pin the argument-spec walk (the round's
own task fails on required_if before the typo is reached, which is why the
second one is there), and neither needs libvirt: both fail before the import
probe. The generator's `delegate_to`/`delegate_facts`/`notify`/handler
scaffolding is dropped - it names hosts and vars only that round's fixtures
had - and the case runs on localhost.

The `Valid booleans include:` enumeration in the WrongType task's message is
convert_bool's frozenset iteration, which reorders per module process;
`Krikri::DivergenceTranscript` sorts only that list's members, so the rest of
the wording is still compared (see the corpus README).

The execution-path divergences (items 2-7 above) need real libvirt, or a
stand-in for the python binding to record real's side, so they cannot be
captured in-process: they are scheduled in
`test/fixtures/divergence/live/cases.txt` and pinned in-process by
`test/integration/virt_net_parity_test.cr`, which drives the plugin against a
fake `virsh` over a JSON state file and asserts the shapes the A/B measured
(fact-key presence, top-level `networks`, `created`, `msg: 0`, the bare
modify msg, the check-mode undefine mutation, and the active-then-inactive
listing order).

**`env.txt`.** `ANSIBLE_COLLECTIONS_PATH=envcoll`: `data/argspecs.json` is a
captured collection snapshot pinning community.libvirt 2.0.0 (see
`src/krikri/collection_runtime_data.cr`), while this box's controller resolves
2.4.0 from site-packages. The two releases' `virt_net.py` differ in exactly
one line - 2.0.0 imports the deprecated `to_native` from
`ansible.module_utils._text`, which is what makes real print the
`[DEPRECATION WARNING]` line krikri reproduces from its baked module_utils
table, and the `Supported parameters include:` list comes from that release's
`argument_spec`. The case ships the 2.0.0 module beside it, the same way 2641
pins community.general 12.5.0 and 2414 pins containers.podman 1.17.0.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Fix.** `scripts/gen_argspecs.py` gained `spec_sources`: a bare
`AVAILABLE_PLUGINS` entry is keyed by its resolved name and its spec read from
the `MODULE_ALIASES` FQCN's module file, so `virt_net` (and `virt_pool`, the
same shape) can no longer fall out of the table. `data/argspecs.json` carries
the resulting `virt_net` entry, extracted with the generator's own code from
community.libvirt 2.0.0 (the table is hand-merged rather than regenerated: a
full regeneration on this box would also pull in 16 unrelated modules and
rewrite 12 existing entries against newer controller collections).
`plugins/virt_net.cr` carries items 2-7 of the divergence list.
