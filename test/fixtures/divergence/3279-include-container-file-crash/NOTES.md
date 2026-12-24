# #3279 - a container include file: value was a swallowed warning, not real's crash

- Issue: https://github.com/weirdbricks/krikri/issues/3279
- Modules: `ansible.builtin.include_tasks` (run-time file resolution)
- Class: behaviour (whole-run refusal vs per-task warning)

**What diverged.** `include_tasks: {file: [x.yml]}` - `validate_task_include_options` returns nil for a container file value, and the parser raised a bare `"include_tasks: missing a file path"`. A bare string raise is a plain Exception, so the per-task rescue degraded it to `Warning: Skipping task ...` and the run exited 0 with an empty recap. Real ansible-core 2.21.6 loads the play, prints the TASK banner, then its linear strategy feeds the `_AnsibleTaggedList` to `DataLoader.path_dwim`, which dies on `given.startswith(...)` with an uncaught AttributeError: the `[ERROR]: Unexpected Exception ...` line plus both Python tracebacks on STDERR, rc=250, no recap (verified live; the dict shape is identical with `_AnsibleTaggedDict`).

**Fix.** The bare raise became a typed native record: the container value survives to the executor, which counterfeits real's path_dwim AttributeError crash (the scalar form's existing len() TypeError render generalised). The parser's long rescue whitelists collapsed into one `TypedRefusal` check in the same change.

**Fixture.** Minimal list-file include only; `expected.out` captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
