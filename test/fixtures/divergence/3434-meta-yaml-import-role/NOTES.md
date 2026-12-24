# #3434 - a static import_role whose own meta/main.yml is invalid YAML

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shape: `subject` (one debug task) with a meta/main.yml that does not parse
- Reached through `import_role: name: subject` (a static import)

**What diverged.** `RoleLoader.dependency_dirs` swallowed the YAML syntax error of
`subject`'s meta/main.yml with a bare rescue, so the static-import preload believed the
role had no dependencies and the failure surfaced only at runtime: krikri printed
`PLAY [localhost]` before the refusal. Real ansible compiles the static import at
load time, so the YAML error is an rc=4 refusal before any play output.

**Fix.** `dependency_dirs` no longer rescues the meta read or parse, so the
`YamlSyntaxError` reaches the parser's load-time refusal path, the same way it does
for a `roles:` entry.
