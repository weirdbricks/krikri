# #2831 - collections installed on the controller's python sys.path stay unsupported

- Issue: https://github.com/weirdbricks/krikri/issues/2831
- Decision: KNOWN_MISSING.md, "Collections on the controller's python `sys.path`
  are not searched (issue #2831)"

**No in-process case can pin this**, because here real and krikri are meant to
differ. A corpus case's transcript is real's and the replay must equal it, and
the limit decision is that krikri reports what real does not: role-not-found /
`couldn't resolve module/action`. So the divergence is recorded as a live repro
and the documented behaviour is pinned by
`test/integration/installed_collections_limit_test.cr`.

**Fixture.** A collection tree with galaxy.yml, meta/runtime.yml, one role and
one python module:

```
site/ansible_collections/ns/col/galaxy.yml
site/ansible_collections/ns/col/meta/runtime.yml
site/ansible_collections/ns/col/roles/installed_role/tasks/main.yml
site/ansible_collections/ns/col/plugins/modules/installed_module.py
```

with the playbook OUTSIDE the tree:

```yaml
- hosts: localhost
  gather_facts: false
  roles:
    - ns.col.installed_role

- hosts: localhost
  gather_facts: false
  tasks:
    - name: call a module from the installed collection
      ns.col.installed_module:
```

**Measured against ansible-core 2.21.6** (`HOME=<scratch>`,
`PYTHONPATH=<scratch>/site`, `-i localhost, -c local`):

- real: `TASK [ns.col.installed_role : ...]` -> `ok: [localhost]` and
  `TASK [call a module from the installed collection]` -> `ok: [localhost]`,
  recap `ok=2` (rc 0),
- real with the tree instead at
  `$HOME/.local/lib/python3.13/site-packages/ansible_collections/ns/col`
  (the `pip install --user ansible` layout): byte-identical result,
- krikri: rc 1, `[ERROR]: The role 'ns.col.installed_role' was not found in:`
  plus its Origin block; and for the module-only play rc 4,
  `[ERROR]: couldn't resolve module/action 'ns.col.installed_module'.`

**Supported route** (also pinned by the regression spec):

- `ANSIBLE_COLLECTIONS_PATH=<scratch>/site` makes krikri resolve the ROLE and
  run it (`ok=1`, rc 0). The collection's MODULE still refuses: collection
  python modules run only from the playbook-adjacent tree.
- Linking the tree beside the playbook as
  `collections/ansible_collections/ns/col` makes BOTH resolve and run, which
  is the layout every role round uses.

The reasoning for the limit (controller-install dependence, release mixing
with the captured argspec/version tables, and the 15 non-hermetic specs a
search-`sys.path` implementation produced) lives in KNOWN_MISSING.md.
