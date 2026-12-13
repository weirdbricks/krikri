# 2262 - bodsch.mariadb: the role filter_plugins import block printed too early

- Issue: https://github.com/weirdbricks/krikri/issues/2262
- Role: `bodsch.mariadb` (ubuntu), round round29938167, krikri 0.9.3414.

## What diverged

The role's `tasks/prepare.yml` opens with a task whose `name:` reads a
gathered fact and whose `vars: params.files` list is a fact-reading template
too. Real ansible renders only the name at the banner, so its first
INJECT_FACTS_AS_VARS block (the name's Origin, prepare.yml:3:9) prints first;
the `params` value is templated at the render that CONSUMES it, and that
compile is the run's first filter-bearing one - which imports the role's
`filter_plugins/*.py`, printing the `_collections_compat` block from
`filter_plugins/mariadb.py`'s own import - and only then does the `files`
leaf's fact read warn (prepare.yml:11:11).

Krikri renders a task's `vars:` eagerly while building the vars context for
the name banner (TaskExecutor#render_task_vars), so that render became the
first filter-bearing compile, and the `_collections_compat` block printed
ahead of the name's fact block. The cold and warm transcripts differed only
in those two blocks' positions (2838 B each side, block 20).

## Fix

`VarSubstitutor.capture_var_deprecations` (the eager pre-render's window)
now also tells `PythonFilterRunner` that an eager `vars:` render is open.
The filter runner holds the import-time deprecation texts such a render
raises, and the next real filter-bearing compile - the consuming render, or
any later template - prints them where real does. A file no real compile
ever follows prints nothing, matching real, which never imports it.

## Case

The role's `prepare.yml` include_vars task copied with its `first_found`
params verbatim, its real `filter_plugins/mariadb.py` (whose
`_collections_compat` import is the trigger), and a `vars/default.yml` for
`first_found` to find (the trimmed role ships no distro-named vars file).
The name spells `{{ ansible_system }}` instead of the role's
`{{ ansible_distribution }} ({{ ansible_os_family }})
{{ ansible_distribution_major_version }}` so the recorded banner stays
independent of the replay machine's distribution; the trigger (a task name
reading a gathered fact) is the role's own.
