# #2640 - ufw's `ufw --version` failure must not report `commands:`

- Issue: https://github.com/weirdbricks/krikri/issues/2640
- Module: `community.general.ufw`
- Class: output gap (extra result key on a failing task)

## What diverged

`community.general.ufw` probes `ufw --version` before it runs a rule
(`ufw_version()`, gated on the comment-support `0.35` cut-off) and fails the
module when the first non-empty line does not parse:

```python
out = execute([[ufw_bin], ["--version"]])
...
if matches is None:
    module.fail_json(msg="Failed to get ufw version.", rc=0, out=out)
```

That `fail_json` is a branch-level one: it passes `rc` and `out`, and **no**
`commands` kwarg. Real Ansible's registered result for this failure is
therefore

```json
{"changed": false, "exception": "(traceback unavailable)", "failed": true,
 "msg": "Failed to get ufw version.", "out": "...", "rc": 0}
```

while krikri attached every command it had already run (`ufw status verbose`,
the `### tuple` grep over the user.rules files, and `ufw --version` itself),
because its result assembly added `commands:` to any failed result with a
non-empty command list:

```json
{"changed": false, "commands": [".../ufw status verbose", "...grep -h '^### tuple' ...", ".../ufw --version"],
 "exception": "(traceback unavailable)", "failed": true, "msg": "Failed to get ufw version.",
 "out": "...", "rc": 0}
```

The `debug` dump pins the whole registered dict, so the extra key fails the
replay exactly as a missing one would.

## Why the case uses a fake `ufw`

The failure is only reachable when the installed ufw reports no parseable
version, which cannot be produced on a host whose ufw works - and a case may
not mutate the machine. `fakebin/ufw`, on the module process's PATH via the
task's `environment:`, answers `status` normally and `--version` with text
`ufw_version()`'s `^ufw.+(\d+)\.(\d+)...$` regex cannot match. The other
non-`commands` failure sites (the two argument guards) are covered by the
sibling case `2640-ufw-branch-direction-guards`.

## Provenance

Found while reviewing krikri's ufw coverage for #2640, and verified against the
reference tree this project targets - ansible-core 2.21.6 + community.general
12.5.0 (`~/.ansible/collections`, the release krikri's baked collection tables
report).
