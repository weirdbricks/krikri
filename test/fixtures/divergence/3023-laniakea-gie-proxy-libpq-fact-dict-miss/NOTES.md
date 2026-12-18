# #3023 - laniakea.galaxy_interactive_tools: check-mode when: chain for a fact-backed dict miss

- Issue: https://github.com/weirdbricks/krikri/issues/3023
- Role: `laniakea.galaxy_interactive_tools` (ubuntu host, round `round29959456`)
- Class: check-mode output gap - missing third `<<< caused by >>>` chain record

**What diverged.** The role's dependency `usegalaxy_eu.gie_proxy` gates
`include_tasks: libpq.yml` on `gie_proxy_setup_libpq`, whose own default
subscripts a literal dict with a gathered fact:

```yaml
gie_proxy_setup_libpq: |-
  {{
      {
        'RedHat': true,
        'Other': false,
      }[ansible_facts.os_family | default('Other')]
  }} and gie_proxy_install
```

On Debian/Ubuntu `ansible_facts.os_family` is `Debian`, so real
ansible-core 2.21.6 prints the three-record chain: the shortened middle link
and the bare `object of type 'dict' has no attribute 'Debian'` cause pinned
at the defining default's value token. krikri only printed the two-record
block because the defining value was re-rendered during the origin scan
without the host's `ansible_facts` dict, so it failed on an undefined
`ansible_facts` instead of reproducing the dict miss.

**Fix.** `value_failure_var_origin` now merges the host's `ansible_facts`
dict spelling alongside the flat fact keys, and `emit_when_error_chain`'s
dict-miss branches pass `host: host` so that merge runs.

`expected.out` is captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case`; the case runs in check mode (`flags.txt`).
