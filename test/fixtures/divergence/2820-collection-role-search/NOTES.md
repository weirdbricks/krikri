# #2820 - a collection playbook cannot see the entry playbook's roles/

- Issue: https://github.com/weirdbricks/krikri/issues/2820

**What diverged.** For a play loaded from a collection playbook
(`- import_playbook: ns.col.roleimp`), real's role search is based on the
IMPORTED file's own directory: `playbook_include.py` loads the collection
playbook through `Playbook._load_playbook_data`, which repoints the loader
basedir at `<collection>/playbooks` before the plays are parsed. Its role
roots are therefore `<collection>/playbooks/roles`, the configured
roles_path and `<collection>/playbooks` (role/definition.py's
`_load_role_path`), plus the play's collection list - which
`_ensure_default_collection` heads with the collection the playbook came
from. The ENTRY playbook's `roles/` is not among them, and real refuses the
whole load (rc=1) with `The role 'somerole' was not found in:
ns.col:ansible.legacy:<paths>`.

krikri resolved roles against the playbook's directory it was handed, but
its search list also contained the process's working directory relative
`roles/<name>` - and that IS the entry playbook's `roles/` (krikri chdirs
to the entry playbook's dir) - so it found and ran the role real cannot
find.

**Fixture.** The issue's own tree: a minimal
`collections/ansible_collections/ns/col` (galaxy.yml, meta/runtime.yml and
`playbooks/roleimp.yml` whose `roles: [somerole]`), `roles/somerole/` at
the entry-playbook root, and `playbook.yml` = `- import_playbook:
ns.col.roleimp`. `expected.out` is real ansible-core 2.21.6's refusal,
recorded by `bin/krikri-capture-case`; `exit_code.txt` pins its rc=1.

**Fixed search roots** (live-verified against 2.21.6 for each, all
`ns.col:ansible.legacy:`-prefixed in a not-found list): a role in the
collection's own `roles/` directory (found via the play's collection list,
and labelled `ns.col.<role>` the way real's `Role#get_name` does), a role
beside the collection playbook (`<basedir>/roles` and `<basedir>`), a
relative role path, a directory named directly under the entry playbook
(real's last-resort `unfrackpath(role_name)`, which resolves against the
process working directory, still the entry playbook's dir).
