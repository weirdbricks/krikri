# #2574 - validate_argument_spec's ArgumentSpecValidator coverage was top-level only

- Issue: https://github.com/weirdbricks/krikri/issues/2574
- Class: output gap (argument validation: every error the action's validator
  collects, and the registered/fatal result shapes around them)

**What diverged.** The action plugin hands
`combine_vars(args_from_task_vars, provided_arguments)` to
ansible-core's `ArgumentSpecValidator`, which collects errors in a fixed
order: alias errors, the no-log walk, unsupported bookkeeping, defaults,
required, type conversion, choices, the recursive sub-spec walk, and the
unsupported-parameters message LAST. krikri's own loop covered required,
top-level type conversion and one nested-dict required check only, so:

- `choices` were never checked (top level, from task vars, list form or
  nested);
- nested sub-specs were not walked (their type/choices/required/unsupported
  checks, `elements: dict` lists, deeper nesting);
- list `elements` were not validated;
- `type: list` accepted a mapping (check_type_list only rejects non-string
  containers);
- converter failure reasons were missing or shortened (bool, float, int, dict,
  list);
- alias handling was absent (`aliases:` spellings, the
  required+default "internal error", "aliases must be a list or tuple");
- the supported-parameters list was unsorted and omitted aliases;
- a missing `argument_spec` arg validated an empty spec instead of raising
  the action's `'"argument_spec" arg is required in args: ...'`;
- the failing registered result's key order, and the passing result shown
  at `-v`, differed from the action's return value.

**Fix.** `Krikri::ArgumentSpecValidation` ports
`ArgumentSpecValidator.validate` (ansible-core 2.21.6
module_utils/common/arg_spec.py + common/parameters.py) over JSON natives:
`ArgumentSpecValidation.validate(spec, parameters)` returns the ordered
`error_messages`; the executor builds `parameters` the way
`get_args_from_task_vars` + `combine_vars` do (spec-named task_vars, then
provided_arguments over them - other vars stay invisible) and drops its
own loop.

**Fixture.** One inline task per shape (each `ignore_errors: true`), plus a
`roles:` play whose meta/argument_specs.yml exercises choices and a nested
sub-spec through the synthesized validation task, and two `debug` tasks
that dump a failing and a passing registered result's keys so the
registered order is pinned too. `inventory.ini` pins the interpreter.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
