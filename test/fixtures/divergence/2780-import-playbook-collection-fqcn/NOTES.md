# #2780 - import_playbook loads a collection playbook by FQCN

- Issue: https://github.com/weirdbricks/krikri/issues/2780

**What diverged.** real resolves an `ns.col.thing` reference through the
collection loader first (`_get_collection_playbook_path`), finding
`<collection>/playbooks/thing.yml` in the playbook-adjacent
`collections/ansible_collections` tree, and runs it. krikri treated the
FQCN as a path relative to the playbook and reported it missing.

**Fixture.** `- import_playbook: ns.col.thing` beside a minimal
`collections/ansible_collections/ns/col` tree (galaxy.yml, meta/runtime.yml
and the playbook). `expected.out` is real ansible-core 2.21.6.
