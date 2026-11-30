# bertvv.bind: bare `ipaddr` still lost the netcommon import deprecations

- issue: #2070 (https://github.com/weirdbricks/krikri/issues/2070)
- role: bertvv.bind v5.1.0 (rocky), round `logs___1796015619/bertvv_bind`
- task: Main BIND config file (verbatim, `roles/bertvv.bind/tasks/main.yml:99`)
- divergence: both engines failed `No filter named 'ipaddr'.` with the same
  task block; real's trailer carried three extra lines, missing from krikri:
  the `ansible.module_utils.common._collections_compat` module deprecation
  and the `to_native`/`to_text` imports from `ansible.module_utils._text`.

## What diverged

`templates/etc_named.conf.j2:183` names the BARE `ipaddr` filter.

ansible-core's builtin runtime redirects that bare name to
`ansible.netcommon.ipaddr` **before** it touches a plugin file, and its
Jinja2Loader then imports the resolved collection's whole `plugins/filter`
package (`pkgutil.iter_modules`). The pinned ansible.netcommon **8.1.0**
ships that package (but no `ipaddr` plugin), so the import runs and its files
print the three deprecations, and the compile still dead-ends at
`No filter named 'ipaddr'.` krikri models the deprecations only for the
explicit `ansible.netcommon.*` FQCN spelling: `filter_provider_collection`
returned nil for a bare name and the package's lines were never emitted
(#2064 had fixed the routing, not this trailer).

## Corpus fit

The play runs the issue's failing task with the offending loop verbatim, so
both engines fail while compiling the template, before any variable is read.
`collections/` carries the pinned ansible.netcommon 8.1.0 / ansible.utils
6.0.0 plugin files the loader imports (the same set case #2063 pinned); the
playbook-adjacent `collections/` tree is play INPUT, and pinning it keeps the
recording independent of what the box has installed (its site-packages
netcommon 8.7.1 has no `ipaddr` plugin either but warns nothing).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2070-bertvv-bind-bare-ipaddr-filter-deprecations`,
never from krikri's own output.

## Fix

`ModuleUtilsDeprecations::BARE_FILTER_REDIRECTS` carries ansible-core's
builtin filter redirect table for the names targeting a catalogued
collection, and `filter_provider_collection` now resolves a bare spelling
through it - so the package import (and its deprecations) is modeled for
`| ipaddr` exactly like `| ansible.netcommon.ipaddr`. An unknown bare name
has no redirect entry, so real imports nothing and this engine stays silent.
