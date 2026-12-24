# #3434 - a static import_role whose tasks/main.yml is invalid YAML

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shape: `rb_tasks` with a tasks/main.yml that does not parse
- Reached through `import_role: name: rb_tasks` (a static import)

**What diverged.** `preload_static_import_role` pre-parses a static import's tasks
and handlers only to surface load-time refusals, and its bare rescue swallowed the
`YamlSyntaxError` of the broken file. The runtime load then reported it after the
`PLAY [localhost]` banner, where real ansible refuses the import at load time with
rc=4 and no banner.

**Fix.** The preload rescue now re-raises file-level load refusals
(`YamlSyntaxError`, `VaultFileError`, `UnreadableFileError`) and programming errors
(`TypeCastError`, `NilAssertionError`, `IndexError`, `KeyError`). Other parse
failures keep the runtime fallback that predates this case.
