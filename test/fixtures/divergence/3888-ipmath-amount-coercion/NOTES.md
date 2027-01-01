# #3888 - ipmath amount skips the argspec int coercion

- Issue: https://github.com/weirdbricks/krikri/issues/3888
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook.
- Class: behavioural bug (the `.j2` template path rejected a numeric string
  amount that real ansible argspec-coerces to int)

**What diverged.** ansible.utils' `ipmath` (and the `nth_usable` filters)
declare `amount`/`offset` as `type: int` in their DOCUMENTATION, and
`AnsibleArgSpecValidator` runs ansible-core's `check_type_int` before the
plugin body. Real 2.21.6 therefore accepts `'5'` (and the integral decimal
`'5.0'`) and returns `1.2.3.9`, while krikri's krikri-jinja registration cast
with `as_i?`, which only accepts a JSON integer and failed a `.j2` template
with "You must pass an integer for arithmetic". The FilterEngine path already
accepted `'5'` but rejected `'5.0'` and used the plugin's own error wording
where real emits the validator's list-repr error.

**Fixture.** The issue's minimal playbook plus a `.j2` template exercising the
same expression (the `.j2` path is the one that failed). The case ships the
pinned ansible.utils 6.0.0 release's filter/module_utils/plugin_utils tree
under `envcoll/` (the same tree #3798's case ships) with
`ANSIBLE_COLLECTIONS_PATH=envcoll`, because the capture machine has no
system-wide install of the collection. Its `ansible.cfg` disables deprecation
warnings and `env.txt` sets `PYTHONWARNINGS=ignore`, same as #3798.

**Expected output** was captured from pinned ansible-core 2.21.6 via
`bin/krikri-capture-case`.
