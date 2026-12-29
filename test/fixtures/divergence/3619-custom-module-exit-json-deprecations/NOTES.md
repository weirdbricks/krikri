# #3619 - custom-module `exit_json(deprecations=[...])` normalization

- Issue: https://github.com/weirdbricks/krikri/issues/3619
- Area: Python module shim / controller result normalization

**What diverged.** A custom module passing `deprecations` to
`exit_json`/`fail_json` had its raw caller shape registered (strings stayed
strings, entries lacked `deprecator`/`collection_name`/`version` nulls) and
krikri never printed the kwarg's own deprecation or the module deprecator
wording. Real ansible-core 2.21.6's `_return_formatted` deprecates the kwarg
(`ansible.builtin`, 2.23) and normalizes every item through `deprecate()`;
the controller then projects each entry as `msg`, `collection_name`, `version`
or `date`, `deprecator`.

The shim now mirrors `_return_formatted` for both `deprecations` and
`warnings`, retains the resolved deprecator on result entries, and
`PluginManager.normalize_module_result` applies the controller's
`_convert_deprecations` + `deprecation_summary` projection while preserving
already-normalized entries.

**Fixture.** `library/krikri_dep_test.py` is the issue's custom module (a
mapping with `collection_name`, a mapping without, and a plain string);
`env.txt` pins `ANSIBLE_DEPRECATION_WARNINGS=1` and `inventory.ini` pins the
interpreter. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6.
