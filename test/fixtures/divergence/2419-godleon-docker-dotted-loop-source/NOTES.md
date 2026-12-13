# #2419 - godleon.docker drops the loop-source leaf's INJECT_FACTS_AS_VARS block

- Issue: https://github.com/weirdbricks/krikri/issues/2419
- Role: `godleon.docker` (round `logs___1796565585/godleon_docker`, ubuntu,
  cold and warm)
- Task: `roles/godleon.docker/tasks/ubuntu.yml:94` "Add specific users into
  Docker group"
- Class: output gap - one deprecation block krikri never printed

**What diverged.** The role's `defaults/main.yml` holds

```yaml
docker:
  version: "latest"
  users:
    - "{{ ansible_user_id }}"
```

and the failing task loops over it: `loop: '{{ docker.users }}'` with
`name: '{{ item }}'`. Real ansible prints THREE INJECT_FACTS_AS_VARS blocks
there - the list item's own declaration (`defaults/main.yml:7:7`), the task's
`name:` value token (`tasks/ubuntu.yml:96:11`), and the
`While processing 'item'` entry (Origin `<unknown>`). krikri printed the last
two and dropped the first, which is what shrank the PLAY RECAP block by 408
bytes in both phases.

**Why krikri had it wrong.** Templating `loop: '{{ docker.users }}'` hands
real ansible the accessed SUBTREE, whose leaves keep the defining position
they were tagged with, so rendering the loop's items reads the fact at the
leaf's declaration. krikri already registered a loop source that is one bare
`{{ name }}` span (`VarSubstitutor.with_preparing_loop_source_container`,
issue #1092), but a DOTTED reference like `{{ docker.users }}` did not match
that shape. Its reads then fell through to the loop keyword's own value
token, which names `docker.users` and never the fact, so the block was
dropped as unplaceable.

**Fix.** `VarSubstitutor.loop_source_container_ref` now resolves a dotted
chain of plain keys as well, returning the base variable plus the access path
below it, and `PreparingVar` carries that access so both the container's
ordered leaf scan and a nested leaf's own render are scoped to the accessed
subtree (and report it prefixed with the access path). Every registration
site - `loop:`, `with_nested:`/`with_together:`/`with_flattened:` - goes
through the same helper. The INJECT_FACTS_AS_VARS message itself is still
decided in the one shared gate, `VarSubstitutor.emit_fact_deprecation`.

**Fixture.** The role's failing task is copied verbatim except for the
module: the real `user:` call would add the running user to the `docker`
group, and a corpus case may not mutate the machine. The divergence is raised
while the loop's items render, before any module runs, so `debug:` pins the
identical transcript (all three blocks, in real's order). `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
