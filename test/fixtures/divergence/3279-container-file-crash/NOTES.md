# #3279 - a container file: value was a swallowed warning, not real's crash

- Issue: https://github.com/weirdbricks/krikri/issues/3279
- Modules: `ansible.builtin.import_tasks` (parse-time file resolution)
- Class: behaviour (whole-run refusal vs per-task warning)

**What diverged.** `import_tasks: {file: [x.yml]}` - `validate_task_include_options` returns nil for a container file value, and the parser raised a bare `"import_tasks: missing a file path"`. A bare string raise is a plain Exception, so the per-task rescue degraded it to `Warning: Skipping task ...` and the run exited 0. Real ansible-core 2.21.6 feeds the `_AnsibleTaggedList` to `DataLoader.path_dwim`, which dies on `given.startswith(...)` with an uncaught AttributeError: the `[ERROR]: Unexpected Exception ...` line plus both Python tracebacks on STDERR, rc=250, before any play output (verified live; the dict shape is identical with `_AnsibleTaggedDict`, and the dynamic `include_tasks:` form crashes the same way after its TASK banner).

**Fix.** The bare raises became typed refusals: a container file value now counterfeits real's path_dwim AttributeError crash (the scalar form's existing len() TypeError render generalised), still losing to the loop refusal on import_tasks. The parser's three long `rescue ex : X; raise ex` whitelists collapsed into one `rescue ex : TypedRefusal` check (the marker the old comment claimed but that did not exist), and the swallow fallbacks re-raise TypeCastError instead of hiding it.

**Fixture.** Minimal list-file import only; `expected.out` captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
