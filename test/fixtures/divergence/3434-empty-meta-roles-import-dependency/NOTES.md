# #3434 - empty meta/main.yml (roles:, import_role and a dependency)

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shapes: `e_empty` (empty file), `e_dash` (only `---`), `e_comment` (only a
  comment), `e_imp` (empty, reached by a static import_role), `e_depparent` depending
  on `e_depchild` (empty meta)
- Real ansible loads every one of these as if it had no meta/main.yml (rc=0)

**What diverged.** `cached_yaml(meta_path)["dependencies"]?` raised on the nil
document of an empty meta file. Under roles: the play was dropped ("Failed to parse
play"); under import_role the preload skipped the task. Under include_role and as a
dependency the role failed at runtime.

**Fix.** A meta file whose document is nil is read as no meta, in every reader of
meta/main.yml (`meta_mapping` in role_loader.cr).
