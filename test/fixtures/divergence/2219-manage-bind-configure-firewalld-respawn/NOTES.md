# 2219 - firewalld's library gate ignored ansible.posix's own respawn ladder

- Issue: https://github.com/weirdbricks/krikri/issues/2219
- Role: `tenhishadow.manage_bind` (rocky), round round29936769, krikri 0.9.3377.

## What diverged

`configure firewalld` reported `changed` (cold) / `ok` (warm) on real ansible
and fataled on krikri:

    [ERROR]: Task failed: Module failed: Failed to import the required Python
    library (firewall) on localhost's Python /usr/bin/python3.12. ...
    Version 0.2.11 or newer required (0.3.9 or newer for offline operations)

That killed the play a task early (`ok=6 changed=2` against
`ok=8 changed=4`), so `install bind-chroot` never ran and the role's
`manage zones` failure - the one both engines eventually reach - went
unreported.

`ansible.posix`'s firewalld `module_utils` imports `firewall` at module level,
and `FirewallTransaction.sanity_check` answers an import failure by calling
`respawn_module("firewall")`: the module re-executes itself under the first of
`_respawn.SYSTEM_PYTHON_INTERPRETERS` (`/usr/bin/libexec/platform-python`, a
typo upstream, then `/usr/bin/python3`, `/usr/bin/python2`, `/usr/bin/python`)
that can import the bindings. On the round's Rocky 9 hosts, interpreter
discovery picks `/usr/bin/python3.12` while firewalld's RPM installs the
bindings into python3.9's site-packages, so the first import fails and
`/usr/bin/python3` carries the module through - real reported changed/ok and
krikri stopped at the gate.

## Case

The role's failing task, copied verbatim from `tasks/firewalld.yml`. The
respawn branch needs a target whose python3.9 has the bindings and whose newer
interpreter does not, which this host cannot be, so this case pins the other
branch - the gate's failure when no system interpreter carries them - and the
respawn branch is pinned by `test/integration/firewalld_respawn_gate_test.cr`.
