# #2574 - the inline argument_spec/provided_arguments are templated at finalization

- Issue: https://github.com/weirdbricks/krikri/issues/2574
- Class: output gap (task-arg finalization of the validate_argument_spec
  action's own args)

**What diverged.** Real finalizes every task arg before the action plugin
runs, so an inline `argument_spec:` literal dict has all its leaves
templated (`type:`, `choices:` entries, `default:` expressions, nested
dicts/lists) and the rendered spec is what the validator - and
`argument_spec_data` on failure - sees. The same applies to
`provided_arguments:` values, and to the whole value when either arg is a
Jinja string. krikri rendered only top-level `default:` strings and, on an
undefined name, reported the failure inside the action plugin ("Validation
of arguments failed:" or a bare "Task failed: ...") instead of the
four-stanza "Finalization of task args" chain whose Origins point into the
playbook (the task's name key, the module key, the failing dict's first
key, then the failing value token). `argument_spec_data` therefore carried
raw `{{ ... }}` text.

**Fix.** The inline form now renders the literal spec tree and the literal
provided_arguments values before validation, reusing the role form's
`render_spec_*` helpers with playbook Origins; an undefined leaf or
whole-value string fails through the new inline finalization block/result
builders (3 stanzas for a whole-value string, 4 for a dict leaf).

**Fixture.** Eight inline tasks: undefined inside `default:`, `type:`, a
`choices:` entry, a nested `default:`, a provided value, a
`provided_arguments:` whole string and an `argument_spec:` whole string;
plus two tasks with resolvable templates whose failure exposes the
rendered `argument_spec_data`. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
