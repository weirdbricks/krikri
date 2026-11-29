# 2020 - arillso.logrotate: fact deprecation Origin points at the with_first_found candidate

- Issue: https://github.com/weirdbricks/krikri/issues/2020
- Role: `arillso.logrotate` (rocky), round `logs___1795925222`
- Evidence: `logs___1795925222/arillso_logrotate/compare_cold.diff` (block 9)
- Previously closed as #1993; the same shape as #1766, reintroduced by the
  RedHat-family distribution-file parse's bare fact keys.

## What diverged

Both engines print one INJECT_FACTS_AS_VARS deprecation block for the role's
first task, but name a different declaration:

```
-Origin: <WORK>/roles/arillso.logrotate/tasks/main.yml:17:19   # ansible
+Origin: <WORK>/roles/arillso.logrotate/tasks/main.yml:6:11    # krikri
```

`tasks/main.yml`'s task-level `vars:` read the distribution facts
(`distribution: '{{ ansible_distribution }}'`), and the `with_first_found:`
candidate list consumes `distribution`/`distribution_version`. Real templates
those values lazily at the candidate render and tags the VALUE, so the block
names the `distribution:` declaration (17:19).

krikri's `VariableSubstitutor.top_level_fact_name?` asks the host's fact store
for the read name's own key spelling: a bare spelling means real injects the
name at the top level (setup's `ansible_*`, but also a module's own bare keys
such as service_facts' `services`). The RedHat-family distribution-file parse
(`/etc/redhat-release` -> `distribution: Rocky`) was merged into the fact
store with its INTERNAL bare keys, so `distribution` looked like an injected
fact. The candidate's `{{ distribution }}` read then tripped the deprecation
at its own line, and the real read inside the value never got the block.

Real's collector keeps those bare keys only internally; setup prefixes every
one of them into ansible_facts, so no bare key is ever a top-level variable.
The fix namespaces the parse's overrides before they enter the store
(`DistributionFacts.namespaced_file_facts`).

On a Debian host the same case is silent because only the RedHat-family
parsers produce bare overrides; the divergence is host-fact dependent, which
is why the round (rocky) caught it and the in-process replay here does not
see a different Origin.

## Case

`playbook.yml` runs the role; `roles/arillso.logrotate/tasks/main.yml` is the
role's `tasks/main.yml` first task copied verbatim. `roles/arillso.logrotate/vars/defaults.yml`
is the only addition, the `defaults.yml` fallback candidate, so first_found
matches on any distribution and the task completes. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
