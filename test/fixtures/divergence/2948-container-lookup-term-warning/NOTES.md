# #2948 - a container lookup term's embedded-template constant did not warn,
# and ALLOW_EMBEDDED_TEMPLATES was never read

- Issue: https://github.com/weirdbricks/krikri/issues/2948
- Class: tier 1 behaviour (task run/skip flips) plus a tier-3 cosmetic
  warning gap in the same code path

**What diverged.** ansible-core 2.19+ puts embedded-template support behind
`ALLOW_EMBEDDED_TEMPLATES` (default on), and with the feature on every
template-looking string constant is re-rendered and warned about once per
Origin - including each templated leaf of a lookup term's container
(`lookup('items', ['{{ pkgs }}', 'x'])`), which krikri re-rendered silently.
krikri also defined the setting without ever reading it: with
`ANSIBLE_ALLOW_EMBEDDED_TEMPLATES=false` real re-renders nothing and warns
nothing, so the quoted constant in `when: '"{{ other }}" == "aa"'` stays
literal and the task is skipped, while krikri rendered it and ran the task.

**Fixture.** The issue's playbook verbatim (the leading comment block shifts
its lines, so the two blocks land at `14:16` and `19:13`). It pins both
halves at once: the container term's warning block - the one krikri was
missing - and the conditional's. The flipped setting is pinned by the sibling
case `2948-allow-embedded-templates-off`, which uses the same playbook with
`env.txt`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
