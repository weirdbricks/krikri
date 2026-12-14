# #2808 - a task argument's block tags stay unrendered where real renders them

- Issue: https://github.com/weirdbricks/krikri/issues/2808
- Found while fixing #2772 (filter chains in task args, which covered no block
  tags)
- Diverged on krikri 0.9.3806 vs ansible-core 2.21.6

**What diverged.** A task argument whose value carries a Jinja block tag was
not rendered by krikri's task-argument finalization in two situations:

- A render that FAILED handed back its own template source instead of failing
  the task: `{% set x = 5 %}{{ x | join(',') }}` reached the debug action as
  that literal text, while real fails the finalization with "The filter plugin
  'ansible.builtin.join' failed: 'int' object is not iterable". The lenient
  give-back-the-text render exists for callers that read a stored value, but a
  module argument is final text.
- A block-tag leaf inside a literal mapping/list collapsed the whole container
  into a JSON string: `set_fact: deep: {a: "{% set x = 'abc' %}{{ x }}"}`
  stored the string `{"a":"abc"}` where real stores the mapping with the leaf
  rendered (`{"a": "abc"}`), because the leaf bailed out of the per-leaf native
  typing and the whole JSON text then went through one flat substitution.

The plain shapes (a block tag mixed with `{{ }}` output, a block-only
template, a block tag held in a variable, a `{% for %}` producing text, a
comment tag, and a block tag that renders nothing) already rendered, so the
case pins them next to the two shapes that did not.

**Fix.** The strict task-argument render now raises like real's templar
(`JinjaRenderer#render_strict!`, keeping real's plugin-failure and unknown-name
wording so the arg-finalization chain wraps it), and a container leaf carrying
a block tag is rendered on its own with the scalar set_fact native-typing rule
(`rewrite_native_json_leaves`), a nothing-emitting block tag staying the real
None.

**Fixture.** The issue's own repro tasks verbatim, plus the shapes the issue
asks to confirm and the two divergent ones. Nothing mutates the host: `debug`
and `set_fact` only. The two failing tasks are `ignore_errors: true` so the
transcript covers everything after them.
