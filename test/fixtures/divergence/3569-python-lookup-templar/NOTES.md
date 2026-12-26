# #3569 - python lookup plugin gets templar=None in its constructor

- Issue: https://github.com/weirdbricks/krikri/issues/3569
- Task: `debug` whose value calls a playbook-local python lookup that uses its `templar`
- Class: tier 1 behaviour (a plugin using `templar` in `__init__`/`run`)

**What diverged.** Ansible's lookup loader passes a real `Templar` over the
play variables; krikri's wrapper passed `None`, so `templar.template(...)` and
`templar.available_variables` raised `'NoneType' object has no attribute ...`.
`templar.template` on a literal inside the plugin file must stay untrusted
(returned unchanged, 2.21's trust check), while playbook strings template.
The case also pins trust per binding: a registered result and an `!unsafe`
scalar reach the plugin's Templar untagged (verbatim `{{ 6 * 7 }}`) as both
a lookup term and a `variables` entry, unlike an authored `vars:` template.

**Fixture.** The plugin sits next to the playbook; `env.txt` hides every
installed collection.
