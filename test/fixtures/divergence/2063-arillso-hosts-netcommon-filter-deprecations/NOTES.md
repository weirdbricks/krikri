# #2063 - arillso.hosts: netcommon filter plugin import deprecations

- Issue: https://github.com/weirdbricks/krikri/issues/2063
- Role: `arillso.hosts` (ubuntu, round `logs___1796008593`, round29933512)
- Class: output gap - line-deprecation, cold and warm, missing lines

**What diverged.** The round's cold and warm STDOUT blocks were identical up to
the trailer, where real ansible printed three extra
`[DEPRECATION WARNING]` lines after the PLAY RECAP:

```
[DEPRECATION WARNING]: The `ansible.module_utils.common._collections_compat` module is deprecated. ...
[DEPRECATION WARNING]: Importing 'to_native' from 'ansible.module_utils._text' is deprecated. ...
[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. ...
```

The role has one `ansible.builtin.template` task whose `etc/hosts.j2` names
`ansible.netcommon.ipaddr` inside the `{% if hosts_inventory_to_hosts %}`
branches (a role default that is `false`, so those branches never run). Jinja2's
compiler still resolves every filter NAME while compiling the template, and
ansible-core's `Jinja2Loader` answers a collection name by importing the whole
`plugins/filter` package of that collection with `pkgutil.iter_modules`
(loader.py's `get_with_context`). The captured `ansible.netcommon` 8.1.0 files
still import the deprecated `ansible.module_utils` paths, so real prints their
lines even though no filter runs; krikri implements the ipaddr family natively
and never touches the python files, so those lines were missing.

**Fixture.** The role's task YAML and `etc/hosts.j2` verbatim, with `become:
true` dropped (the round ran as root; passwordless sudo is not part of the
case) and `hosts_file` redirected to a scratch `hosts.out`. `flags.txt` runs
`--check`, the round phase that already showed the divergence and which never
applies the root owner/group the role defaults ask for.

`collections/ansible_collections/ansible/{netcommon,utils}` carries the pinned
release's files the scan imports (the three `plugins/filter` files up to
`parse_xml.py`, their `plugin_utils` counterparts,
`module_utils/network/common/utils.py`, and ansible.utils'
`module_utils/common/{argspec_validate,utils}.py`) - the playbook-adjacent
`collections/` tree is play INPUT, and this pins the 8.1.0/6.0.0 release the
round used so the recording does not depend on what the box has installed
(the box's site-packages carries netcommon 8.7.1, which has migrated off the
deprecated imports and prints nothing).

**Fix.** `ModuleUtilsDeprecations::FILTER_DIR_IMPORT_DEPRECATIONS` models the
deprecated imports each catalogued collection's filter directory still makes
in the captured release, and `PythonFilterRunner#scan_for_filter_use` emits
them where real compiles a template (the AST filter-name walk already used for
the `filter_plugins` scan gate). `FILTER_DIR_MIGRATION_BOUNDARIES` stops
modeling once a captured release no longer makes the imports (netcommon 8.2.0,
ansible.utils 6.1.0).

`fakebin/ip` (reached through `env.txt`'s PATH) supplies the host's IPv4 default
route, so the case does not depend on the replay machine's network (issue #2952).
