# #2712 - inventory directory: group_vars missed cross-file group membership

- Issue: https://github.com/weirdbricks/krikri/issues/2712
- Class: inventory parse (directory source merging + group_vars discovery)

**What diverged.** The case's own `inventory.ini` is a DIRECTORY (the corpus
harness passes it as `-i inventory.ini`). `00-web.ini` declares the host,
`01-prod.ini` makes `web` a child of `prod`, and `group_vars/prod.yml` sets
`myvar`. Real ansible resolves `myvar=prod_file`; krikri parsed each source
on its own and applied `group_vars` before the merge, when group `prod` had
no hosts, so `myvar` read undefined. `parse_directory` now re-runs the
adjacent group_vars/host_vars pass over the merged inventory.

**Fixture.** `inventory.ini/` is the directory inventory itself (00-web.ini,
01-prod.ini, group_vars/prod.yml); the playbook prints `myvar` and
`group_names`. `expected.out` was captured from real ansible-core 2.21.6.
