# #2417 - a collection-hosted role's meta dependency: the search list lost the collection prefix

- Issue: https://github.com/weirdbricks/krikri/issues/2417
- Found by: the validation gate's own re-derivation of the issue on this box
- Class: output gap (`verify.testcol:` missing in front of the dependency's search list)

## What diverged

When a role shipped by a collection declares a `meta/main.yml` dependency
that cannot be resolved, ansible-core reports the dependency search list
with the DECLARING role's own collection in front of `ansible.legacy`:

```
The role 'missing_dep' was not found in: verify.testcol:ansible.legacy:<paths>
```

`RoleMetadata._load_dependencies` builds that list as
`owner._role_collection` (prepended), then the declaring role's own
`collections` (empty in practice: a role's `meta/main.yml` ones are applied
AFTER its dependencies load), then `ansible.legacy`. krikri's shared builder
assumed every dependency list was `ansible.legacy:`-only, so it dropped the
collection name - a legacy declaring role's list (reproduced alongside this
case with the same role under `roles/`) really is `ansible.legacy:`-only,
which is why the gap only showed for a collection-hosted one.

## Case

The role lives where a collection ships it
(`collections/ansible_collections/verify/testcol/roles/declarer`), which is
how a collection-hosted role is resolved without installing anything; the
play names it by FQCN. Its only content is the failing `meta/main.yml`
dependency and a placeholder task the failure never reaches, so nothing runs
on the host. `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
