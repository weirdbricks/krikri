# 2371 - jtprogru.hosts: a `when:` naming a collection filter drops its import deprecations

- Issue: https://github.com/weirdbricks/krikri/issues/2371
- Role: `jtprogru.hosts` (ubuntu), round `logs___1796487818`, round29941515

## What diverged

Cold, warm and check all ended three `[DEPRECATION WARNING]` lines short of
real's trailer, after the PLAY RECAP:

```
[DEPRECATION WARNING]: The `ansible.module_utils.common._collections_compat` module is deprecated. ...
[DEPRECATION WARNING]: Importing 'to_native' from 'ansible.module_utils._text' is deprecated. ...
[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. ...
```

The role's `hosts | set internal IP.` task loops over the host's own IPv4
addresses and gates on

```yaml
when: host_prefix | ansible.netcommon.network_in_usable( item )
```

`ansible.netcommon` 8.1.0 no longer ships a `network_in_usable` filter, so the
task dies with `Syntax error in expression: No filter named
'ansible.netcommon.network_in_usable'.` on both engines. Real still prints the
three lines: Jinja2's compiler asks ansible's loader for the name, and
`Jinja2Loader` answers a collection-qualified name by importing that
collection's WHOLE `plugins/filter` package (`pkgutil.iter_modules`) before it
can report the name missing - and netcommon 8.1.0's filter directory still
imports the deprecated `ansible.module_utils` paths.

krikri emitted those lines only when a *template* compiled filter names
(`PythonFilterRunner#scan_for_filter_use`, issue #2063). A `when:`/`until:`
expression is compiled by the same Jinja environment but went through
`ConditionalEvaluator`'s own compile-time name gate, which resolved the name
without ever modelling the directory import.

## Fix

`ConditionalEvaluator#validate_filter_names` - the shared compile-time name
gate for `when:`/`until:` expressions - now routes every filter name it
resolves through `PythonFilterRunner.emit_collection_filter_import_deprecations`,
the same emission funnel the template/expression compile scans use, which takes
its texts from `ModuleUtilsDeprecations.filter_import_deprecation_texts`.

## Case

The role's failing task verbatim, with the play adapted to run it against
localhost (`gather_facts: false`, the loop list pinned to one literal address
instead of the host's own gathered `ansible_all_ipv4_addresses`, which would
put the recording host's address into the transcript). The `collections/` tree
is the pinned netcommon 8.1.0 `plugins/filter` package plus the module_utils it
imports, the same subset case #2063 ships; real resolves it from the
playbook-adjacent `collections/ansible_collections` and prints the three lines.
