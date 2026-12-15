# #2948 - ALLOW_EMBEDDED_TEMPLATES=false still re-rendered and warned

- Issue: https://github.com/weirdbricks/krikri/issues/2948
- Class: tier 1 behaviour (a conditional that must skip instead runs)

**What diverged.** With `ANSIBLE_ALLOW_EMBEDDED_TEMPLATES=false` real
ansible stops re-rendering template-looking string constants: the container
lookup term's leaves reach the plugin verbatim (so the command echoes
`['{{ pkgs }}', 'x']`) and the quoted constant inside
`when: '"{{ other }}" == "aa"'` stays literal, which compares unequal to
`aa` so the task SKIPS - one ok task, one skipped task, no warning. krikri
rendered both and warned, running the conditional and reporting `ok=2`.

**Fixture.** The sibling case's playbook verbatim; `env.txt` pins the
setting, the form both engines read ahead of the ini.
`test/unit/ansible_config_test.cr` pins the env-over-ini precedence.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
