# #2803 - sum(start=<container>) renders JSON text instead of Python repr

- Issue: https://github.com/weirdbricks/krikri/issues/2803

**What diverged.** Jinja2's `sum` is CPython's builtin `sum(iterable, start)`,
i.e. `operator.add` folded from the start value. `start=` may therefore be a
list (the shape a role uses to concatenate per-item lists), and real
ansible-core keeps that list as the value of the task argument: `debug: msg="{{
[[1, 2], [3]] | sum(start=[]) }}"` prints a real list, and a `.j2` template
renders it as Python repr (`[1, 2, 3]`), never as JSON text.

krikri's hand-rolled `sum` concatenated the list items into the correct value,
but the engine-side `sum` only added numbers, so the whole-span structural
evaluation failed, the task argument fell back to the JSON-compact render, and
`debug` printed the string `"[1,2,3]"`. The same container-start shapes also
silently coerced instead of failing: a scalar element was concatenated as an
empty list, a dict start and a string start were summed as `0`.

**Confirmed against real 2.21.6.** The play pins each branch:

- list start, list elements: concatenation.
- list start, scalar element: `can only concatenate list (not "int") to list`;
  a dict element names the controller's lazy wrapper
  `_AnsibleLazyTemplateDict`.
- dict start, no elements: the start dict itself (`{}`); any element makes the
  generic operator error `unsupported operand type(s) for +:
  '_AnsibleLazyTemplateDict' and '<element type>'`.
- string start: CPython's `sum()` refuses a str start before adding anything,
  so even an empty input fails with `sum() can't sum strings [use
  ''.join(seq) instead]`; it is not a join.
- `.j2` template: successful list/dict results render through Python repr,
  with single quotes and spaces (`['a']`, `['x', 'y']`, `{}`).

**Fixture.** The list/dict/string start shapes as loop-free task arguments
(`ignore_errors: true` so the transcript covers every failure), plus a
template file that pins the repr rendering of the successful shapes and the
unchanged numeric default.

**Capture note.** `env.txt` pins `PYTHONWARNINGS=ignore`, the same
capture-machine cryptography warning 2772 suppresses; everything else is real
ansible-core 2.21.6's own transcript.
