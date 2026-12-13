# #2640 - ufw's branch-level `direction` / interface-pair guards

- Issue: https://github.com/weirdbricks/krikri/issues/2640
- Module: `community.general.ufw`
- Class: output gap (task fails on real Ansible, succeeds on krikri) + a wrong
  command actually run on the firewall

## What diverged

`community.general.ufw` validates `direction` against the full choice list
(`in, incoming, out, outgoing, routed`) for every command, so a `rule:` task
that says `direction: routed` or `direction: incoming`, and a `default:` task
that says `direction: in` or `direction: out`, all pass argument-spec
validation. The per-command guards live inside `main()`'s command loop and are
the only thing that rejects them:

```python
elif command == "default":
    if params["direction"] not in ["outgoing", "incoming", "routed", None]:
        module.fail_json(
            msg='For default, direction must be one of "outgoing", "incoming" and "routed", or direction must not be specified.'
        )
...
elif command == "rule":
    if params["direction"] not in ["in", "out", None]:
        module.fail_json(
            msg='For rules, direction must be one of "in" and "out", or direction must not be specified.'
        )
    if not params["route"] and params["interface_in"] and params["interface_out"]:
        module.fail_json(msg="Only route rules can combine interface_in and interface_out")
```

krikri implemented neither guard, so each of the three tasks reported `ok` and
ran a command real Ansible never runs:

| task | real Ansible | krikri (before) |
| --- | --- | --- |
| `rule: deny` + `direction: routed` | fails, `For rules, direction must be one of "in" and "out", or direction must not be specified.` | `ufw allow routed from any to any`, `ok` |
| `rule: allow` + `interface_in`/`interface_out` without `route` | fails, `Only route rules can combine interface_in and interface_out` | `ufw allow in on eth0 out on eth1 ...`, `ok` |
| `policy: allow` + `direction: in` | fails, `For default, direction must be one of "outgoing", "incoming" and "routed", or direction must not be specified.` | `ufw default allow in`, `ok` |

The `commands:` list compounded it: the pre-state probes (`ufw status verbose`
and the `### tuple` grep) run before the loop, so a task that fails in a branch
would carry them - except real ufw.py's branch-level `fail_json(msg=...)`
passes no `commands` kwarg at all, so the registered result has none. krikri
attached every accumulated command to every failed result. Both halves are
pinned by the `debug` dumps in `playbook.yml`.

The fourth task is the control: `route: true` with both interfaces is legal
and must keep running (and its `commands:` list is pinned too).

## Why the case uses a fake `ufw`

The module's whole observable surface is the argv it builds and the result
dict it returns; a real firewall is neither available nor allowed in-process
(a case may not mutate the machine). `fakebin/ufw`, put on the module
process's PATH by each task's `environment:`, answers the version/status
probes and echoes `Rules updated`, so the transcript is host-independent and
still pins the exact argv through the `commands:` list.

## Provenance

Found while reviewing krikri's ufw coverage for #2640. Verified against the
reference tree this project targets - ansible-core 2.21.6 + community.general
12.5.0 (`~/.ansible/collections`, the release krikri's baked collection tables
report) - by A/B-diffing 30+ hand-written ufw task shapes on both engines with
a fake `ufw` on PATH; these three were the only output differences. The
`insert_relative_to` arithmetic, which differs between community.general 12.x
and 13.x, matches 12.5.0 (the pinned target) and is not part of this case.
