# 2162 - andrewrothstein.pkg-upgrade: fact deprecation from a value an is-defined test resolves

- Issue: https://github.com/weirdbricks/krikri/issues/2162
- Role: `andrewrothstein.pkg-upgrade` (rocky), round `round29935699`
- Evidence: `logs___1796138320/andrewrothstein_pkg-upgrade/compare_cold.diff`

## What diverged

The round's PLAY RECAP area differs by one whole
`INJECT_FACTS_AS_VARS` block: real prints three, krikri two. The one krikri
missed is Origin'd at the role's `vars/RedHat.yml:10:25`, the value

```yaml
pkg_upgrade_update_cmd: '{{ pkg_upgrade_update_cmds[ansible_distribution_major_version]["update"] }}'
```

(`vars/RedHat.yml:11:26`, `pkg_upgrade_upgrade_cmd`, printed in both engines:
its task's `when:` is a COMPOUND clause, which krikri evaluates through the
strict-undefined probe and so renders the value. The update task's `when:` is
the bare `pkg_upgrade_update_cmd is defined`.)

## Why

A whole-condition `is defined` test is answered leniently here - krikri reads
the stored value's own template text and probes it without registering which
VALUE is being rendered. Real answers the same test by templating the name,
which reads every top-level fact the value spells, and ansible-core tags each
stored value with its own defining position - so the warning points at the
value's line in the included vars file, not at the `when:` clause that
triggered the render. With no value registered, the read had no placeable
Origin and krikri stayed silent rather than mislabel it.

Both values are undefined on the round's Rocky host because
`pkg_upgrade_update_cmds` only carries '7' and '8' keys while
`ansible_distribution_major_version` is 9, so both gated tasks skip - the
templating (and the warning) happens while the test decides that.

## Case

`playbook.yml` runs the role verbatim with its `tasks/main.yml`,
`defaults/main.yml` and `vars/RedHat.yml` as shipped. The role's own
`vars/Debian.yml` carries two plain package-manager commands, which the case's
controller-side `with_first_found:` would pick before `RedHat.yml`; this copy
keeps `RedHat.yml`'s two fact-subscripting values instead, with dict keys no
distribution's major version matches, so both gated tasks skip rather than run
a package manager. The reads, their Origins and the task verdicts are those of
the round. `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
