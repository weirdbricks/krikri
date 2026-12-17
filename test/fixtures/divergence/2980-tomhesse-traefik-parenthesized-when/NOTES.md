# tomhesse.traefik: `Install package fact dependencies` non-boolean when: origin

- issue: https://github.com/weirdbricks/krikri/issues/2980
- role: tomhesse.traefik (round `logs___1797463734/tomhesse_traefik`)
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Install package fact dependencies`, `tasks/preflight.yml:7` - a
  `when: (_pkg_fact_req)` on a task-level vars template that renders a
  non-empty string, so the strict conditional check rejects it.
- divergence: the strict non-boolean error named the `when:` token
  (`tasks/preflight.yml:12:9`) as the tested value's origin, where real
  ansible-core 2.21.6 names the `_pkg_fact_req` value token
  (`tasks/preflight.yml:14:20`).

## What diverged

The operand is a bare variable wrapped in outer parentheses. Real's data
lineage looks through the enclosing parens and labels the variable's defining
site; krikri's origin decorator matched only an unparenthesized bare name and
fell through to the compound-expression when-token fallback. Stripping
balanced outer parens with the same helper the and/or chain walker uses makes
the bare-name origin branch run for parenthesized operands too.
