# #3434 - a static import_role whose handlers/main.yml is invalid YAML

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shape: `rb_handlers` with a handlers/main.yml that does not parse (its
  tasks/main.yml is valid)
- Reached through `import_role: name: rb_handlers` (a static import)

**What diverged.** The same preload rescue as `3434-tasks-yaml-import-role`, on the
handlers file: the `YamlSyntaxError` was swallowed, and the banner printed before
the runtime load reported it. Real ansible refuses at load time, rc=4, no banner.

**Fix.** See `3434-tasks-yaml-import-role/NOTES.md`; the same narrowed preload rescue
covers handlers, which the preload loads with the role's tasks.
