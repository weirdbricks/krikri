# #2836 - an unresolvable `action:`/`local_action:` fails like real, not like a skip

- Issue: https://github.com/weirdbricks/krikri/issues/2836
- Class: behaviour (task dispatch, legacy `action:`/`local_action:` directives)

## What diverged

A legacy `action:`/`local_action:` directive naming a literal that resolves
to neither an action nor a module is not validated at load time by either
engine, but krikri took its graceful unavailable-module path:
the task printed `skipping:` and the run ended rc=4 with the "uses
unimplemented plugin" report. Real ansible-core 2.21.6 does not resolve the
directive at load at all (ModuleArgsParser takes its name as the action
without validating it) and resolves it per host in
Task._post_validate_args, so a reached task FAILS (rc=2) with the
two-segment `Cannot resolve '<name>' to an action or module.` chain. Only
the mapping form (`action: {module: nosuch}`) already matched, from issue
#666.

The parse-time load refusal for a name krikri's baked tables prove absent
(a tombstoned removal, an FQCN whose collection the capture never saw, a
name the pinned release ships nothing for) was also wrong for a directive:
real defers all of them to the same runtime failure (`action: ec2_remote_facts`
and `action: nosuchns.nosuchcol.nosuchmod` both fail per host, where krikri
refused the whole playbook with `couldn't resolve module/action` rc=4).

The case covers the four shapes from the issue in one play, each behind
`ignore_errors: true` so a single play can show all of them: the issue's own
`action: echo hi` (free-form string with arguments), `local_action: echo hi`,
a nonexistent FQCN, and the mapping form. `ignore_errors` only adds the
`...ignoring` line and the recap counters after the failure; the failure
chain itself is identical to the bare repro. The mapping form's deprecation
warning is on stderr, which the capture appends after stdout.

No module ever executes, so no task here can mutate the machine.
