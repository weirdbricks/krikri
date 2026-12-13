# #2516 - philnewm.gnome: `| combine` over a piped list of dicts

- issue: #2516 (https://github.com/weirdbricks/krikri/issues/2516)
- role: philnewm.gnome (ubuntu, round `logs___1796922416/philnewm_gnome`)
- phase: cold (`compare_cold.diff`) and warm
- task: `roles/philnewm.gnome/tasks/gnome_extensions.yml:86`
  (`Install system-wide gnome-extension dconf defaults`)
- divergence: ansible `changed`, krikri fatal
  `Failed to render template: line 0: dictsort expects a mapping`; krikri
  ended the play there and printed no `Include gnome themes` task at all.

## What diverged

The task before it builds the fact the template sorts:

```yaml
gnome_extension_dconf_settings: >-
  {{ gnome_extensions
     | selectattr('dconf_settings', 'defined')
     | map(attribute='dconf_settings')
     | list
     | ansible.builtin.combine }}
```

`ansible.builtin.combine` flattens its WHOLE term list one level before
merging (`flatten(terms, levels=1)` in ansible-core's `plugins/filter/core.py`),
so a piped list of dicts becomes several merge terms and the fact is a single
mapping - `type_debug` says `dict` on both engines. Krikri only flattened the
positional arguments and passed a non-hash piped value straight through, so
the fact stayed a list and the template's `| dictsort` failed on it.

## Corpus fit

`expected.out` is the full transcript of this case's `playbook.yml`, captured
from pinned real ansible-core 2.21.6 with
`bin/krikri-capture-case test/fixtures/divergence/2516-philnewm-gnome-dconf-combine-list`.

`playbook.yml` is the round's two tasks copied verbatim (`become:` dropped -
the case runs on the machine it writes on - with `owner:`/`group:`/`notify:`
and the handler they would have called), rendering the role's own
`templates/gnome-extensions.j2` byte for byte over the role's own
`defaults/main/extensions.yml`. The one path adaptation is the template's
destination: `flags.txt` moves
`gnome_systemwide_extensions_default_dconf` from `/etc/dconf/db/local.d/...`
to a file in the replay's scratch directory, because a case may not mutate the
machine. A last, non-role task prints that file, because the divergence is the
dconf text the render produces - the template task's own `changed` line cannot
show it, and `--diff` would have pinned the action's per-run staging path.
