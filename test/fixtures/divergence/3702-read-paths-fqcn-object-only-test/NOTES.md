# 3702 - expression_read_paths: FQCN object-only test does not narrow lazy container

- Issue: https://github.com/weirdbricks/krikri/issues/3702

`object_only_test?` compared the full dotted test name against
`OBJECT_ONLY_TESTS`, so `p is ansible.builtin.string` was not recognized as
an object-only test and rendered every direct member of the lazy container.
Real ansible-core 2.21.6 hands the test only the container itself and never
renders the sibling's pipe lookup.
