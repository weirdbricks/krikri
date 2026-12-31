# Issue #3821

- Issue: https://github.com/weirdbricks/krikri/issues/3821
- Diverged: `{{ [{'a':1},{'a':2}] | sum('a') }}` failed the task here with
  "The filter plugin 'ansible.builtin.sum' failed: sum() can't sum strings
  [use ''.join(seq) instead]" where real ansible-core 2.21.6 sums the `a`
  attribute and prints `3`.
- Why: Jinja's `sync_do_sum(environment, iterable, attribute=None, start=0)`
  binds positional arguments left-to-right, so the first positional argument is
  `attribute`. Krikri's `sum` override in `krikri_jinja_filters.cr` read
  `attribute` from kwargs only and then fell back to `args[0]` as the *start*
  value, so `'a'` reached the string-start check and was refused by CPython's
  `sum()` wording. The krikri-jinja engine's own `sum` already binds
  `args[0]`/`args[1]` correctly; only the override (which exists for the
  attribute-miss hint and container-start shapes, issues #2772/#2803) dropped
  the positional binding.
- Fix: the override binds `args[0]` to `attribute` and `args[1]` to `start`
  (kwargs still win for `attribute`), and delegates to the engine's `sum`
  with the positional attribute stripped (the mapped items must not be
  re-attrgettered) and a positional start moved into the `start` kwarg.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.