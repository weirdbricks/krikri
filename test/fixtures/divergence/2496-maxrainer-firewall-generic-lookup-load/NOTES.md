# #2496 - maxrainer.firewall_generic: a lookup plugin that cannot load is reported ahead of an undefined term

- Issue: https://github.com/weirdbricks/krikri/issues/2496
- Role: `maxrainer.firewall_generic` 0.3.7 (rocky), round round29947325
- Class: output gap - the task fails either way, but with a different error.

## What diverged

`roles/maxrainer.firewall_generic/tasks/main.yml:9`:

```yaml
- name: read variable for rules from Excel file
  set_fact:
    fw_rules: "{{ lookup('rules', fw_rules_file) }}"
```

`fw_rules_file` is defined nowhere in the role, and the role's own
`lookup_plugins/rules.py` does `import pandas` at module scope, which the
controller does not have. ansible-playbook reports only the plugin load
failure - "The lookup plugin 'rules' failed to load: No module named
'pandas'" - while krikri reported the undefined term beside it
("'fw_rules_file' is undefined").

## Why

ansible's `lookup()` resolves the plugin through its loader - which imports
the file - before it templates the lookup terms
(`_internal/_templating/_jinja_plugins.py`'s `_invoke_lookup`), so a plugin
that cannot load never lets a term be resolved. krikri templated the terms
first and only dispatched the plugin afterwards.

The block shape follows too: a plugin file whose module-level import fails
raises the bare `ImportError`, which gives ansible's Display no cause to
walk, so the reason stays INLINE on the params stanza. A plugin that wraps
its import failure (community.hashi_vault's `raise ... from`-style
`HashiVaultHVACError` carrying `missing_required_lib`'s text) is the shape
that splits into a fourth Origin-less stanza; both were live-verified
against ansible-core 2.21.6.

## Case

`playbook.yml` runs the role's failing task through the role itself, so the
Origin lines point at the role's own tasks file. Only the role's
`tasks/main.yml`, `defaults/main.yml` and `lookup_plugins/rules.py` are
shipped - the role's host-state steps (SRX/PANOS/FortiGate/ASA config)
never run, because this task fails first.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
