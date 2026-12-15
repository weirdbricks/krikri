# #2906 - omit inside a container value is not dropped

- Issue: https://github.com/weirdbricks/krikri/issues/2906
- Modules: `ansible.builtin.debug`, `ansible.builtin.set_fact`,
  `ansible.builtin.find` (all core)
- Class: behaviour - real drops the key/member, krikri delivered a
  sentinel or an empty string to the module and degraded a `set_fact`
  mapping to a JSON string.

**What diverged.** `omit` is ansible's magic value for "this member does
not exist". Real applies that rule to every container it templated, not
just to a task argument whose whole value was omit: a `debug:` `msg:`
mapping lost the `dropped:` key, a `set_fact:` mapping lost it and stayed
a real mapping, and a list member disappeared. krikri left
`"dropped": ""` in the msg mapping, stored
`"{\"kept\":true,\"dropped\":\"\"}"` as the fact (the sentinel forced the
whole mapping back to the flat string substitution), kept `""` in the
list, and sent a `find:` `paths:` list's omitted member as an empty path,
which made the plugin warn `Skipped '' path ... '' is not a directory` -
a warning real never prints.

**Why.** `src/krikri/param_sentinels.cr` documents omit as a whole-param
concern, and the two container walkers treated an omit leaf as a reason
to abandon the structured walk (`native_typed_container_value`) or as
ordinary text (`msg_leaf_rendered`). Ansible's template finalizer drops
such a member outright, which is the same `elide_omitted` rule the Jinja
engine already applies inside its own literals.

**Fixture.** The playbook is the issue's own repro plus a `find:` call
whose `paths:` is the issue's `type: list` argument shape; the omitted
path member is what separates real (no warning, `matched: 0`) from
krikri. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6.
