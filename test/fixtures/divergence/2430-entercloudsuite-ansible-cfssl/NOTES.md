# #2430 - entercloudsuite.ansible_cfssl drops a filter-chain loop source's INJECT_FACTS_AS_VARS block

- Issue: https://github.com/weirdbricks/krikri/issues/2430
- Role: `entercloudsuite.ansible_cfssl` (round `logs___1796634152`, ubuntu,
  cold and warm)
- Task: `roles/entercloudsuite.ansible_cfssl/tasks/create_cert.yml:7` "Create
  Certs | Show vars certificate directive"
- Class: output gap - one deprecation block krikri never printed

**What diverged.** The role's `defaults/main.yml` holds

```yaml
certificate_directive:
  ca:
    path: "{{ certificate_base_path }}/ca"
    ...
  node_certificate:
    path: "{{ certificate_base_path }}/node/{{ ansible_hostname }}"
```

and the failing task loops over it through a filter chain:
`with_items: "{{ certificate_directive | dict2items }}"` with `debug: var:
item`. Real ansible prints one INJECT_FACTS_AS_VARS block at the `path:` leaf's
own declaration (`defaults/main.yml:93:11` in the role). krikri printed
nothing, which is what shrank the PLAY RECAP block (3596 B ansible, 200 B
krikri) in both phases.

**Why krikri had it wrong.** Two halves of one mechanism, both shared:

1. `ExpressionReadPaths` treated a filter's operand as reaching only the
   container's DIRECT members, so the fact-reading leaf one level below
   (`node_certificate` -> `path`) was marked "unreached" and the block was
   dropped before it could be emitted (issue #2144's gate). `dict2items`
   hands its operand's members back inside its RESULT, and the operation's own
   finalization walks them, so real renders them at any depth.
2. Rendering that container happened outside any registered "value being
   templated", so even a reached leaf had no placeable Origin
   (`VarSubstitutor.fact_read_origin` found no preparing value).

**Fix.** `VarSubstitutor.with_preparing_container` is the one registration
every site that renders a resolved container OUTSIDE its own variable's
preparation now goes through - a loop source's container and a filter chain's
head (`ExpressionEvaluator#retemplated_lookup_value`) - and
`ExpressionReadPaths` keeps a `dict2items`/`items2dict` operand's members
reached at any depth. The INJECT_FACTS_AS_VARS message itself is still decided
in the one shared gate, `VarSubstitutor.emit_fact_deprecation`, and the one
Origin resolver, `VarSubstitutor.fact_read_origin`.

**Fixture.** The role's `Show vars certificate directive` task is copied
verbatim; the role's other tasks in that file install packages, create a
directory tree under `/etc/ssl` and shell out to `cfssl`, none of which a
corpus case may do, and the divergence is raised while the loop's ITEMS
render, before any module runs. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.

**Not covered here.** The role's `hosts:` list also carries a whole-span
`"{{ ansible_fqdn }}"` entry. A whole-span fact leaf's value keeps its
deprecate tag, so real warns AGAIN when the loop item is re-read (`While
processing 'item'` plus the `var: item` value token). krikri still prints only
the first block for that shape; this case pins the block the loop source
itself dropped, which is the one that shrank the PLAY RECAP.
