# tomhesse.traefik: `Install package fact dependencies` zero-output template type

- issue: https://github.com/weirdbricks/krikri/issues/2991
- role: tomhesse.traefik (round `logs___1797481419/tomhesse_traefik`)
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Install package fact dependencies`, `tasks/preflight.yml:7` - a
  `when: (_pkg_fact_req)` on a task-level vars template whose package-manager
  branch is selected. On Rocky (`ansible_pkg_mgr: dnf`) the false branch
  renders zero output nodes, so real ansible keeps the value as `None` and
  fails the strict conditional check with `NoneType` at `'<unknown>'`.
- divergence: krikri's task-var render stringified that zero-output template
  to `""`, so the conditional failed with `str` at the variable's defining
  site (`tasks/preflight.yml:14:20`) instead of `NoneType` at `'<unknown>'`.

## What diverged

A template whose AST is only block tags and produces zero output nodes
renders to `None` in real ansible, not the empty string; a same-shaped span
`{{ '' }}` keeps `""`. Krikri scattered that decision across several
re-render sites with a `raw.includes?("{%") && rendered == ""` gate, and the
task-vars / include-vars renderers and the conditional evaluator's bare-var
lookup bypassed it (the conditional lookup also ignored block-only templates
without a `{{` token). The rule now lives once in
`VariableSubstitutor::Rerender.zero_output_blank?` / `#rendered_value`, and
every render site - task vars, include role vars, `if_templated`, the loop
item renderer, `JinjaRenderer#rerender_string_value`, `VariableLookup`,
the template lookup and the conditional evaluator - routes through it.

## The case

`playbook.yml` is the role's failing task verbatim, run against localhost
with the gathered facts pinned to a Rocky package manager (`dnf`).
`expected.out` is real ansible-playbook 2.21.6's transcript.
