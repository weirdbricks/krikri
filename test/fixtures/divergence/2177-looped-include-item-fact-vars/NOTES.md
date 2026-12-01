# #2177 - riemers.ansible-gitlab-runner's looped include blocks vanished

- Issue: https://github.com/weirdbricks/krikri/issues/2177
- Role: `riemers.ansible-gitlab-runner` 2.1.2 (ubuntu), round `round29936016`
- Class: output gap - blocks present in ansible's transcript, absent in
  krikri's

**What diverged.** The role's `defaults/main.yml` holds
`gitlab_runner_runners: [{name: "{{ ansible_hostname }}"}]`, so a loop item's
`name` leaf is a deprecated top-level fact's own value. ansible-core prints an
INJECT_FACTS_AS_VARS block for each templating operation that consumes it: the
leaf's declaration while the loop source renders, then the include's own
`vars:` value token (`tasks/main.yml:16:32`) when a task the include loaded
reads that value, and the include's `when:` item token
(`tasks/config-runner.yml:25:7`) when the conditional reads the leaf. krikri
printed only the leaf's declaration.

**Fix.** A looped include's per-item `vars:` render and its `when:`
evaluation now run inside the loop-item fact state, so a read of an item that
IS a deprecated fact's own value trips the block at that value's token; the
readings the include's `vars:` render records also survive into the render
that consumes them (a task the include loaded) instead of being dropped when
that task re-renders the already-resolved value.

**Fixture.** The role's two looped includes - the `vars:` one from
`tasks/main.yml`, the `when:` one from `tasks/config-runner.yml` reached
through the same nested include the role uses - with the modules replaced by
`debug:` and both value expressions kept verbatim. The included tasks do not
read the loop item themselves: that read is a separate ansible behaviour (a
loaded task's own read of a tagged leaf) and would blur this case. The
`when:`-clause block reproduces only on the role's own full chain, so this
case pins the leaf-declaration and include-`vars:` blocks; the `when:` half
was verified against ansible-core 2.21.6 by running the unmodified role in
check mode, where its `config-runner.yml:25:7` block now matches.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
