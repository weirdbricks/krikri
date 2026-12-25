# #3480 - static import_role undefined name: refusal stream

- Issue: https://github.com/weirdbricks/krikri/issues/3480
- Modules: `ansible.builtin.import_role` (parse-time name templating)
- Class: behaviour (load refusal + exit code)

**What diverged.** A static `import_role:` name referencing an undefined fact (`{{ ansible_os_family }}`) is refused at load time: real ansible-core 2.21.6 prints the plain `'ansible_os_family' is undefined` `[ERROR]` block with its Origin to stderr, rc=1, before any play output (live-verified with stdout and stderr captured separately). Krikri already rendered that block; its no-render fallback in the `StaticImportRoleUndefinedError` rescue printed the `[ERROR]` line to stdout with `puts` instead (issue #3480), now stderr.

**Fixture.** Minimal undefined-fact role name only; `expected.out` captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`; the fallback stream is pinned by the CLI test.
