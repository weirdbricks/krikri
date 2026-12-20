# #3121 - kpg virt_pool: connection/argspec validation order diverges

- Issue: https://github.com/weirdbricks/krikri/issues/3121
- Rows: the seed-3114 kpg virt_pool sweep (microVM golden with libvirtd),
  10 of 20 rows divergent in two root-cause classes:
  `0544d3fcabd1` (8 rows: 000023/000024/000025/000027/000029, both modes)
  and `a1387fad46ed` (000026's chaos row)
- Class: behaviour / structured output - failures real ansible raises
  before the name/command state machine, krikri raised after it (or not
  at all)

**What the rows actually said.** Real ansible-core 2.21.6 validates a
virt_pool task in this order (community.libvirt 2.0.0's `virt_pool.py`):

1. `AnsibleModule(argument_spec=...)` construction - types, then
   choices, then the `UnsupportedError` for any parameter outside the
   spec (ansible's `ArgumentSpecValidator.validate()` appends it to its
   error list LAST, so `errors[0]` is all that ever surfaces).
2. the `import libvirt` (`HAS_VIRT`) and `import lxml` (`HAS_XML`) probes.
3. `core()`'s first statement, `VirtStoragePool(uri, module)` ->
   `LibvirtConnection.__init__` -> `libvirt.open(uri)`.
4. only then the name/command state machine.

Krikri's port ran the name/command state machine first and validated
neither the URI nor unknown parameters up front, so a chaos `uri:
wkjqds` printed `storage pool 'avytda' not present, but xml not
specified` / `state change requires a specified name` / `build requires
1 argument: name` where real printed `no connection driver available for
URI 'wkjqds' does not include a driver name`, and a hallucinated
`xml_bogus:` parameter was silently ignored where real failed
`Unsupported parameters for (community.libvirt.virt_pool) module:
xml_bogus. Supported parameters include: autostart, command, mode, name,
state, uri, xml (pool).`

**Fixture.** Four tasks, module arguments verbatim from the sweep's
000026/000023/000024/000025 rows (the generator's
delegate_to/register scaffolding dropped, `ignore_errors: true` kept,
the case runs on localhost). They pin the three order axes the rows
diverged on: the unsupported-parameter check ahead of everything, the
connection check ahead of the command dispatch (`command: build` with a
pool nothing defines), ahead of the name check (`state: present` with no
name), and ahead of the command's own argument check (`command: build`
with no name).

**The connection message is libvirt's, not virsh's.**
`libvirt.open(uri)` fails inside the client library before any daemon
contact for a URI with no driver-name scheme:
`virConnectOpenInternal` (libvirt `src/libvirt.c`) reports
`URI '<uri>' does not include a driver name` under `VIR_ERR_NO_CONNECT`,
whose message template (`src/util/virerror.c`) composes it into `no
connection driver available for URI '<uri>' does not include a driver
name` - exactly what `str(libvirtError)` and real's `fail_json(msg=...)`
report. Verified against libvirt 11.3.0 (`python3-libvirt` +
`virsh` 11.3.0 extracted from Debian trixie): `virsh --connect <bad>
uri` prints the same text as its SECOND `error:` line, ahead of virsh's
own `failed to connect to the hypervisor` wrapper. The port reproduces
the scheme-less composition statically and maps any other failed open
through that virsh shape (`connection_error_msg`).

**`tools/virsh` and `environment:`.** Krikri's port probes for the
`virsh` binary as its stand-in for the module's `import libvirt`, and
neither the recording box nor CI has any libvirt tooling installed - so
without a stand-in both engines would fail the HAS_VIRT probe and never
reach the checks under test. The task-level `environment:` prepends the
case's own `tools/` directory to PATH (the only harness-supported way to
give a case a binary at a scratch-dependent path); the stub is never
executed, because every task fails at validation or at libvirt's
client-side URI parsing.

**`env.txt`.** `ANSIBLE_COLLECTIONS_PATH=envcoll` pins the community.libvirt
2.0.0 module beside the case (the 2635 case's rationale: the argspec
krikri targets). This box's controller resolves 2.4.0 from site-packages;
the two releases' `virt_pool.py` are byte-identical, but the case keeps
the pinned file so the `Supported parameters include:` list cannot drift
from the spec the port was written against.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (with `python3-libvirt` importable so the module
reaches `libvirt.open`), against this case verbatim.

**Fix.** `plugins/virt_pool.cr` mirrors `main()`/`core()`'s order: the
`AnsibleModule` construction block gains the unsupported-parameter check
(after the type/choices checks, which real surfaces first), and the
connection is validated after the HAS_VIRT probe and before any
name/command handling. Unit tests in `test/unit/virt_pool_test.cr` pin
the order (unsupported before connection before the state machine, and
the HAS_VIRT probe still ahead of the connection check) on the plugin
binary directly.

**Not captured here: a live libvirtd.** The daemon-dependent rows of the
same sweep (000028's `state change requires a specified name` after a
successful open, and the happy-path `command:` states) need a running
libvirtd to reach the state machine at all; they are listed in
`test/fixtures/divergence/live/cases.txt` for a real-host round.
