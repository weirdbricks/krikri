# #3480 - static import undefined path: refusal stream

- Issue: https://github.com/weirdbricks/krikri/issues/3480
- Modules: `ansible.builtin.import_tasks` (parse-time path templating)
- Class: behaviour (load refusal + exit code)

**What diverged.** A static `import_tasks:` path referencing an undefined fact (`{{ ansible_os_family }}`) is refused at load time: real ansible-core 2.21.6 prints the `[ERROR] ... / <<< caused by >>>` block to stderr, rc=4, before any play output (live-verified with stdout and stderr captured separately). Krikri already rendered that block; its no-source-position fallback in the `StaticImportUndefinedError` rescue printed `Error parsing playbook:` to stdout with `puts` instead (issue #3480), now stderr.

**Fixture.** Minimal undefined-fact import path only; `expected.out` captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`; the fallback stream is pinned by the CLI test.
