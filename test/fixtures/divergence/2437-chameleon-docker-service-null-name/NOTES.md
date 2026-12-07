# #2437 - chameleon.docker_service: a null `name:` for systemd_service

- Issue: https://github.com/weirdbricks/krikri/issues/2437
- Role: `chameleon.docker_service` (round 29944277, ubuntu, cold + warm)
- Class: `flush-handlers|cold|changed` for the handler
  (`RUNNING HANDLER [... : restart service]`, block 8, 389 B ansible vs
  365 B krikri) and the same root cause on the warm phase's
  `TASK [... : Ensure service is started and enabled]` (434 B vs 509 B).

**What diverged.** The role's defaults leave `service_name:` null
(`defaults/main.yml:2`), so both of its `ansible.builtin.systemd_service`
calls pass `name: "{{ service_name }}"` as a whole-span template over a
null variable. Real ansible's Jinja returns Python None for that, and
AnsibleModule's `required_by` check reads a None value as ABSENT
(module_utils/common/validation.py's check_required_by is the one
argument-spec check that tests `parameters[key] is None`), so real fails
the task before running systemctl:

    [ERROR]: Task failed: Module failed: missing parameter(s) required by 'state': name
    fatal: [host]: FAILED! => {"changed": false, "msg": "missing parameter(s) required by 'state': name"}

krikri treated the natively-None param as an empty string, so its
required_by check saw a name and ran the module: cold reported
"Service is in unknown state" (with an extra `"status": {}`), warm
reported "Unable to enable service : Failed to mangle unit name or path
'': Invalid argument".

**Fix.** `Krikri.required_by_error` is now the one decision+wording for
required_by everywhere (the executor's argspec preflight, the systemd/
xml/git/ufw plugins, iptables' own validator and the aws sub-spec
check), reading a natively-None parameter as absent while an empty
string is still given, exactly like validation.py.

**Fixture.** The role's warm-phase task verbatim, with `become` dropped
(a corpus case runs unprivileged); `service_name` is the role's own
default (a bare `service_name:`, null), so the task renders exactly as
it did in the round. The task must not run on a real system: nothing is
started or enabled, everything fails at argument validation.

`inventory.ini` pins the local interpreter so both engines record the
same (absent) interpreter-discovery warning.
