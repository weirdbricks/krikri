# #3435 - a dependency's broken meta/main.yml under a static import_role

- Issue: https://github.com/weirdbricks/krikri/issues/3435
- Role shape: `subject` imports nothing itself but depends, in its meta/main.yml,
  on `m_depbad`, whose own meta/main.yml does not parse
- Reached through `import_role: name: subject` (a static import)

**What diverged.** `RoleLoader.dependency_dirs` (the tolerant walk behind
`enqueue_static_import_scope`) rescued every exception twice: the parse of the
dependency's meta/main.yml vanished into "no dependency" and the walk's outer bare
rescue returned an empty list. The static import then printed `PLAY [localhost]` and
failed at runtime, where ansible refuses at load time with rc=4 and no banner.

**Fix.** The outer bare rescue is gone: a meta file that cannot be read or parsed
propagates as the load-time refusal it is. The inner rescue keeps the tolerant
contract only for `TypedRefusal` and `Vault::Error` from `parse_role_entry`: the
runtime load of that dependency reports the same refusal with its Origin.
