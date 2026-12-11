# #2640 - ufw must pin LANG=C on the commands real Ansible pins it on

- Issue: https://github.com/weirdbricks/krikri/issues/2640
- Module: `community.general.ufw`
- Class: output gap (`msg` carried ufw's translated text) + `changed` drift on
  non-English targets

## What diverged

Every `community.general.ufw` invocation except one goes through the module's
own `execute()` helper:

```python
def execute(cmd, ignore_error=False):
    cmd = " ".join(map(itemgetter(-1), filter(itemgetter(0), cmd)))
    cmds.append(cmd)
    (rc, out, err) = module.run_command(cmd, environ_update={"LANG": "C"})
```

`ufw` is a translated program, so that pin is what makes the `Status: active`,
`Logging: on (low)`, `Default: deny (incoming), ...` and `Skipping adding
existing rule` lines the module parses always English. krikri ran the same
commands with the task's `environment:` untouched, so on a target whose locale
is not English it read the translated text: the pre/post `status verbose`
snapshot came back translated and was returned verbatim as the result's `msg`,
and the module's own `Status:` / `Logging:` / `Default:` regexes - written for
the English wording - stopped matching, which also flipped `changed` for
`logging:`/`default:` tasks (a missing `Logging:` match counts as a change).

The one command real does NOT pin is the `ufw status numbered` position probe
(a bare `module.run_command([ufw_bin, "status", "numbered"])`), so krikri must
leave that one unpinned too.

## How the case pins it

No non-English locale has to be generated on the machine: `fakebin/ufw`
answers in the language it is handed (`LANG=de*` → `Status: aktiv`,
`Logging: an`), and the task runs under `environment: LANG=de_DE.UTF-8`. An
engine that pins `LANG=C` for its ufw calls gets English back; one that does
not gets German, which then shows up in the result's `msg` and, through the
`Logging:` line, in `changed`. The recorded `commands:` list stays bare in
both engines, exactly as real records it (the pin lives in the process
environment, not in the command string).

## Provenance

Found while reviewing krikri's ufw coverage for #2640 and verified against the
reference tree this project targets - ansible-core 2.21.6 + community.general
12.5.0 (`~/.ansible/collections`, the release krikri's baked collection tables
report). 12.5.0 pins `LANG` alone; later releases (13.x) also add
`LANGUAGE`/`LC_ALL`, and krikri follows the pinned 12.5.0.
