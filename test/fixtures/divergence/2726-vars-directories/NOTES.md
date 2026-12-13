# #2726 - group_vars/host_vars directories and .json vars files were ignored

- Issue: https://github.com/weirdbricks/krikri/issues/2726
- Class: inventory variable loading (per-entity vars file discovery)

**What diverged.** Real's `host_group_vars` vars plugin loads every file
under `group_vars/<group>/` and `host_vars/<host>/` (recursively, in sorted
filename order) and also accepts `.json` - and extensionless - files for the
single-file form. krikri probed only `<name>.yml`/`<name>.yaml` at the top
level, so directory vars read as undefined and a directory named `web` was
ignored in favour of the lower-precedence `web.yml` beside it.

**Fixture.** `w1` gets a `group_vars/web/` tree (`a.yml`, `b.yml`, a `sub/`
directory, `d.json`, extensionless `e`, and a `.txt` that must be skipped)
beside `group_vars/web.yml`, which the directory must shadow. `d1` pins the
single-file `.json` forms: `group_vars/db.json` for its group and
`host_vars/d1.json` for the host. `common` is set by both `a.yml` and `b.yml`
so the transcript pins filename order (later file wins). `expected.out` was
captured from real ansible-core 2.21.6.
