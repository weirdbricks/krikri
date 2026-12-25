# #3449 - vars-dict read origin drifted from fact-read origin

- Issue: https://github.com/weirdbricks/krikri/issues/3449
- Modules: `ansible.builtin.debug` (vars-dict deprecation)
- Class: behaviour (deprecation Origin attribution)

**What diverged.** `vars_dict_read_origin`'s leaf arm resolved the
leaf inside the raw container only, without the access subtree the
reading operation subscripted and without the whole-container
first-leaf fallback `fact_read_origin` carries, so a vars read through
`{{ dd.inner }}` was attributed to the reading task instead of the
`inner:` leaf's own line. The leaf arm now mirrors the fact arm
(access subtree, first-leaf fallback for whole-container reads, first
vars-naming leaf under a narrowed access), and a container-only
preparation probe resolves the same first vars-reading leaf instead of
falling back to the reading task's token, so the probe and the real
leaf render claim the same Origin. `vars_leaf_components` returns the
first vars-reading leaf in declaration order.
