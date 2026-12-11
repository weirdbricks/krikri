# #2626 - ping's `data:` echo and its `data: crash` failure shape

- Issue: https://github.com/weirdbricks/krikri/issues/2626
- Module: `ansible.builtin.ping`
- Class: output gap (registered result + `[ERROR]`/`fatal:` wording on the
  module's documented crash path)

## The stats rows this issue was filed for are not ping's

All three `kpg_playbook` rows filed under `module='ping'` resolve to another
module's diff. `kpg` names a playbook after its FIRST module, and this issue's
rows were the playbook's lead module, not the task that differed:

- `9dbdf6eae4a1` (`kpg___1794616929`, `kpg___1794616929-check`, playbook
  `000001-multi-ping-chaos.yml`) is triage issues #1237/#1239 - the second
  task, `mount_facts: mount_binary: 81`, which krikri accepted where real
  rejects it (`argument 'mount_binary' must be a string or null, not 81`).
  The ping task itself is a context line (`ok: [target]`) in the recorded
  diff. Fixed the same day by `00e2c4c7f`/`2384c73cf`; #1239's closing
  comment is "not reproducible on current main" with a generator replay.
- `170eae134601` (`kpg___1794171553-check2`, `000008-multi-ping-chaos.yml`)
  is #1008/#1011 - the `reboot:` task's local-connection guard in `--check`,
  which fired once per module group. #1008's own comment says it outright:
  "Nothing about ping/replace/rpm_key differs; those playbooks only carry the
  reboot task as their second step."

## Replayed on current `main`

`000001-multi-ping-chaos.yml` replayed verbatim (the playbook #1237 shipped)
through the generator in both modes against the current build: the `Ping #1.0`
line, the `mount_facts` refusal and the `ignored=1` recap are byte-identical;
the only diff is the order the three identical `target*` hosts interleave
their `ok:` lines in (parallel forks), which a one-host podman row cannot hit.
A ping-led playbook whose second task is the chaos'd `reboot:` from #1008
under `--check` is likewise identical, refusal and `...ignoring` included.

## What this case pins

Found by this issue's ping parity review against ansible-core 2.21.6, with a
hand-written matrix replayed through `ansible-playbook` and krikri-playbook
side by side (the #2646/#2647 review pattern - there is no role YAML to copy
because no round hit this):

- `data: crash` is upstream's own documented "induce an exception" example
  (`ping.py`'s `raise Exception("boom")`). Real ansible's AnsibleModule
  top-level handler reports it as a **module crash**: the `[ERROR]` block and
  the `fatal:` line both say `Task failed: Module failed: boom`, and the
  registered result carries
  `{"changed": false, "failed": true, "exception": "(traceback unavailable)",
  "msg": "Task failed: Module failed: boom"}`. krikri modelled it as a plain
  fail_json (`"msg": "boom"`), which is the shape `PluginResult.module_crash`
  exists for.
- The echo itself is pinned alongside it: `data` defaults to `pong`, an
  explicit `data:` (YAML null) becomes `""` (not `pong` - real's
  `check_type_str(None)` returns the empty string), and a non-string scalar is
  `str()`-ified (`81` -> `"81"`), the shape `kpg`'s `WrongType` chaos produces
  for a str-typed option.

Known residual gap, NOT covered here (needs the shared param wire, not ping):
a container-typed `data:` (`data: [a, b]`, `data: {k: v}`) is `str()`-ified by
real ansible (`"['a', 'b']"`, `"{'k': 'v'}"`) while krikri's literal-argument
demotion hands the plugin the comma-join/JSON text (`"a,b"`,
`'{"k":"v"}'`). A literal YAML list reaches a plugin with no surviving
"this was a list" marker, so this cannot be fixed inside `plugins/ping.cr`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
