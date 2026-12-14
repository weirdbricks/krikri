# #2820 - a path-imported collection playbook resolves its collection's roles

- Issue: https://github.com/weirdbricks/krikri/issues/2820

**What diverged.** The same role search roots as the FQCN case beside this
one, reached through the other import spelling. `playbook_include.py` treats
a playbook imported by PATH as a collection playbook too when the path sits
inside a configured collection root (`_get_collection_name_from_path`): the
collections list real orients the play's roles against then heads with
`ns.col`, so a bare role name that only the collection's own `roles/`
directory ships resolves there, and the role runs as `ns.col.collrole`.
krikri resolved such a role's name against the plain roles/ roots only and
reported it missing.

**Fixture.** `playbook.yml` imports
`collections/ansible_collections/ns/col/playbooks/roleimp.yml` by path;
its three plays reach `collrole` (which lives at
`collections/ansible_collections/ns/col/roles/collrole`) through `roles:`,
`include_role:` and `import_role:` - the load-time and runtime role paths
alike. `expected.out` is real ansible-core 2.21.6 running it (every
`ns.col.collrole : debug` banner is the part that pins the collection
scope), recorded by `bin/krikri-capture-case`.
