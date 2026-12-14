# #2749 - `ansible.builtin.fileglob` had no arm on the krikri-jinja engine

- Issue: https://github.com/weirdbricks/krikri/issues/2749
- Class: behaviour (the lookup failed instead of returning the matching paths)

**What diverged.** `fileglob` is a built-in lookup plugin, and every
built-in had a krikri-jinja dispatch arm except this one. A task argument
still reached the hand-rolled evaluator's copy
(`ExpressionEvaluator#evaluate_lookup_fileglob`), but inside a `.j2`
template - and anywhere else the engine's own `lookup()` runs - the name
fell through to the python-plugin dispatcher and the task failed with
`The lookup plugin 'fileglob' was not found.` Real answered with the
matching path list for `query()` and the comma-joined paths for
`lookup()`.

**Why.** `KrikriJinjaLookups.lookup` had a `case name` arm for every
other built-in; without a `when "fileglob"` the `else` branch handed the
name to `python_lookup`. The fix mirrors the hand-rolled implementation:
an absolute pattern globs as given, a relative one is probed against the
role/play search stack (`<role>/files/` first, then the role root and
its `tasks/` dir, then the playbook dir; first root yielding matches
wins), no sort because real returns `glob.glob()`'s readdir order, and
an empty match list stays `[]`.

**Fixture.** The issue's repro adapted to localhost, once as a task
argument (hand-rolled path) and once inside a template (engine path).
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
