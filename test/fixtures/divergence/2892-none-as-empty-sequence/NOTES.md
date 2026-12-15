# #2892 - None is accepted as an empty sequence by unique/list and through variables

- Issue: https://github.com/weirdbricks/krikri/issues/2892
- Class: behaviour (a task real ansible fails succeeded here), plus the
  structured type of `| list` over a `None` operand

**What diverged.** Real ansible fails a task that pipes a `None` operand into
a filter that ITERATES it, and answers an empty LIST for the Jinja generator
filters:

- `{{ none | unique }}` / `{{ none | list }}` -> rc 2, "The filter plugin
  'ansible.builtin.unique' failed: 'NoneType' object is not iterable".
  krikri printed `[]` / `""` and exited 0.
- Through a variable (`v: "{{ none }}"`): `{{ v | join(',') }}` -> rc 2 with
  "The filter plugin 'ansible.builtin.join' failed: 'NoneType' object is not
  iterable" where krikri printed "", and `{{ v | first }}` -> rc 2 with the
  same wording where krikri reported "No first item, sequence was empty."
- `{{ none | select('equalto', 1) | list }}` (and `map(attribute=)`,
  `selectattr`, `rejectattr`, `reject`) is a real LIST `[]` in real ansible;
  krikri printed the STRING "[]".

**Why.** Three points, all live-verified against ansible-core 2.21.6:

1. Jinja's non-generator iterable filters (do_list, do_unique, ...) call
   Python's `list()`/`set()` on the operand, which raises TypeError for None.
   The krikri-jinja engine's `unique` answered an EMPTY sequence through a
   lazily-failing generator and its `list` raised a bare Crystal-classed
   error, and `ExpressionEvaluator#evaluate_with_filter`'s blanket rescue
   demoted that class of failure to the hand-rolled fallback chain, which
   treats None as an empty sequence. The wrapper now names the filter with
   real's wording and the rescue keeps it, the same way it already keeps a
   filter's `has no length` TypeError.
2. Jinja's generator filters open with `if value:` (seen in jinja2's
   `select_or_reject`/`sync_do_map`), so a FALSY operand yields nothing -
   that is why real answers `[]` there. The engine's implementations iterate
   eagerly; they now short-circuit to an empty generator for a falsy scalar.
3. A variable whose own value is one whole span keeps the expression's native
   type in real ansible, so `v: "{{ none }}"` IS None. This evaluator's filter
   chain head re-rendered such a value as TEXT, where Python's None prints as
   "", which then read as an empty sequence. An empty text render whose
   structured evaluation is None now keeps the None.

**Fixture.** The issue's own repro tasks, with `ignore_errors` so one run
compares all of them. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
