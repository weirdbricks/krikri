# #2183 - riemers.ansible-gitlab-runner's looped include warns at its when: token

- Issue: https://github.com/weirdbricks/krikri/issues/2183
- Role: `riemers.ansible-gitlab-runner` 2.1.2 (ubuntu), round `round29936016`
- Class: line-origin - a deprecation block krikri printed and ansible did not

**What diverged.** The role's `tasks/main-unix.yml` "Register GitLab Runner"
looped `include_tasks:` carries `vars: actual_gitlab_runner_name: "{{
gitlab_runner.name | default(...) }}"` and `when: gitlab_runner.token is
defined or gitlab_runner_registration_token | string | length > 0`. The loop
items come from the role's defaults, whose `name` leaf is `{{
ansible_hostname }}` - a deprecated top-level fact's own value - so
ansible-core prints the INJECT_FACTS_AS_VARS block for that leaf while the
loop source renders and, for the skipped item, at the loop var's own
`loop_control.loop_var` token (`tasks/main-unix.yml:36:15`). krikri printed
one extra block, at the `when:` token (`32:9`).

**Fix.** ansible-core keeps a loop item's members unrendered until an access
reaches them, so a read of the loop variable alone (`gitlab_runner.token is
defined`) never runs the tagged leaf's template and prints nothing. krikri
now records, per item, the key/index paths of the members that ARE a
deprecated fact's value, and only trips the block when the templating
operation in progress reads one of them - judged by the same expression
read-path walk that already narrows a lazy container (issue #2144), applied
to the clause probes (`VariableLookup#resolve`, the strict-undefined probe)
that resolve a dotted loop-item path outside JinjaRenderer's own scopes.

**Fixture.** The role's `tasks/main-unix.yml` include task verbatim (with
its `loop:`, `loop_control:` and both value expressions unchanged), the
role's own defaults entry (no `token` key, so the `when:` reads only a
sibling of the tagged leaf and the item skips), and a `register-runner.yml`
that reads nothing. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
