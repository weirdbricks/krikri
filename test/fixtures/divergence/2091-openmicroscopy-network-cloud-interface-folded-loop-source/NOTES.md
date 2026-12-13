# 2091 - openmicroscopy.network-cloud-interfaces: no deprecation for a folded block scalar loop source

- Issue: https://github.com/weirdbricks/krikri/issues/2091
- Role: `openmicroscopy.network-cloud-interfaces` (rocky), round `logs___1796038575`
- Evidence: `logs___1796038575/openmicroscopy_network-cloud-interfaces/compare_cold.diff`

## What diverged

The role's `network cloud | add nics` task writes its loop source as a
folded block scalar:

```yaml
  with_items: >
    {{
      network_cloud_interfaces | default(ansible_interfaces) |
      select('search', network_cloud_interface_regex) | list
    }}
```

Rendering it reads `ansible_interfaces`, so real ansible prints the
INJECT_FACTS_AS_VARS deprecation (plus the "Deprecation warnings can be
disabled..." header on the first one of the run), Origin'd at the scalar's
own START - the `>` indicator on the `with_items:` line. krikri printed no
block at all for that task.

`ResultDisplay.loop_source_origin` resolved the key line's own value token,
but for a non-empty remainder it required the FACT NAME to appear on the key
line itself; with a block scalar the expression lives on the indented lines
below, so the name was never found and the read had no Origin, which
suppresses the warning (a read krikri cannot place stays silent rather than
mis-label it). Real tags the whole scalar at the indicator, so the name match
now looks through the block's continuation lines and the Origin is the
indicator's column.

## Case

`playbook.yml` runs the role; `roles/` carries the role's `tasks/main.yml`
and `templates/` file verbatim apart from two localhost adaptations: the
`find` path and the template `dest` point into the scratch copy's absent
`absent/` directory (so the task fails the same way the round's did - dest
directory missing - without touching `/etc`), and `become: yes` is dropped
for the same reason. `network_cloud_interfaces` is pinned in the play's
`vars:` because the fallback fact list's order is randomised by ansible
itself between runs, which would make the recording unreplayable; the
expression still resolves `ansible_interfaces` inside `default()`, so the
deprecation still fires. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
