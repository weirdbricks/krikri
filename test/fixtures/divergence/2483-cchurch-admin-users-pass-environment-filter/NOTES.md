# cchurch.admin-users: a @pass_environment filter was called without the environment

- issue: #2483
- role: cchurch.admin-users (ubuntu)
- round dir: logs___1796823838/cchurch_admin-users (round 29947073)
- phase: cold and warm (block 7)
- task: create admin user groups
- round versions: krikri 0.9.3582 (debug) at d8a64c22adcb, ansible-playbook [core 2.21.6]

## Divergence

`tasks/main.yml` loops over the role's own filter:

    with_items: "{{ admin_users | admin_users_unique(attribute='username') | list }}"

`filter_plugins/main.py` exposes jinja2's `do_unique` (its own `unique`,
since ansible's `unique` shadows jinja's) under that name. `do_unique` is
declared `@pass_environment` and, because it has an async counterpart, is
wrapped by jinja2's `async_variant`, whose wrapper reads `args[0].is_async`
before it forwards anything. Real ansible calls it as
`do_unique(environment, value, attribute=...)`, so `args[0]` is its
`AnsibleEnvironment` (`is_async == False`) and the filter yields an empty
generator; the loop is empty and the task skips.

krikri's filter wrapper only knew about `@pass_context`, so it called
`do_unique(value, attribute='username')` - the piped value landed in the
environment slot - and the whole task failed where real ansible skips:

    The filter plugin 'admin_users_unique' failed:
    '_AnsibleLazyTemplateList' object has no attribute 'is_async'

Exit codes: ansible 0, krikri 2; the remaining tasks of the role then never
ran (7 skipped tasks against 0).

The same hole covered `@pass_eval_context`, and the `.j2`/template call
site (`KrikriJinjaFilters.ensure_python_filter`) plus the whole
test-plugin path did not even use ansible's wording for a plugin that
raised, because only one of the callers re-worded the runner's private
"custom filter '<name>' failed: ..." text.

## Fix

`PythonPluginWrapper::PASS_ARG_SUPPORT` (`src/krikri/python_plugin_wrapper.cr`)
is now the single copy of the pass-argument rules both wrappers splice into
their own script: it resolves the declaration the way jinja2's own
`_PassArg.from_obj` does (context / eval context / environment, jinja2 >= 3.0
or the 2.x markers) and supplies that argument ahead of the piped value. A
`@pass_environment` plugin gets a real `AnsibleEnvironment` (plain jinja2,
then a stub, when this interpreter cannot import it), so `.is_async`,
`.getitem` and even `type(environment).__name__` match what a plugin sees
under real ansible. A filter may also return a generator - jinja2's
`do_unique` does - so the wrapper materializes one into a list instead of
shipping `str(generator)`.

`PythonPluginWrapper.failure_message` is the one wording for a plugin that
raised ("The filter plugin '<name>' failed: <cause>"), raised by
`PythonFilterRunner#call_filter` / `PythonTestRunner#call_test` themselves,
so every call site reports ansible's text instead of krikri's internal
phrasing.

## Corpus fit

`playbook.yml` is the round's failing task verbatim (the loop source and the
`when:` unchanged, `admin_users` = the role's empty default supplied as a
play var), and `filter_plugins/main.py` is the role's own file, unmodified.
With the loop source resolvable the loop is empty, so the task skips and
`group:` never executes: no root, no packages, no host state.
