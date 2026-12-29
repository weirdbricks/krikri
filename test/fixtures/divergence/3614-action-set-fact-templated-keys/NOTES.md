# #3614 - set_fact templated keys were leniently rendered and lost their Origin

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: action-plugin parameter templating / error chain

**What diverged.**

- `set_fact: {"{{ 'bad-name' }}": 1}`: real's two-segment chain blames the key's
  own YAML Origin and appends the "Variable names must be strings..." help
  paragraph; krikri showed only the task-level Origin and no help.
- `set_fact: {"{{ nosuch }}": 1}`: real fails with `Task failed: 'nosuch' is
  undefined` (caused-by Origin at the key token); krikri leniently rendered the
  key to the literal `"undefined"` and successfully created that fact.

**Fixture.** Minimal localhost set_fact tasks; the valid templated key proves
rendering still works when the variable exists.
