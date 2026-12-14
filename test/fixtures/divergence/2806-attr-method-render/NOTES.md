# #2806 - rendering a bound method from attr('items') fails unlike real

- Issue: https://github.com/weirdbricks/krikri/issues/2806

**What diverged.** `attr` is Python's `getattr`, so
`{{ {'a': 1} | attr('items') }}` yields a bound method (krikri's #2768
fix hands that back and the CALLED form already matched). Consuming the
method itself differed: real refuses to put it into variable storage,
failing the task with `Error rendering template: Type 'method' is
unsupported for variable storage.` and printing the method's repr as the
chain's innermost record, while krikri raised its own JSON-conversion
error. `| string` prints the same repr on real
(`<bound method _AnsibleLazyTemplateDict.items of {'a': 1}>`), and
`| to_json` fails inside the filter plugin with `Object of type 'method'
is not JSON serializable by the 'tagless' profile.`.

**Fixture.** One task per consumption shape the issue named: the direct
debug msg, set_fact storage, `| string`, `| to_json`, a method extracted
into a `{% set %}` and then called into a fact (which succeeds), and the
bare `{{ }}` through a `.j2` template file (which fails through the
template action's own chain, one level shallower than a task arg).

**Capture note.** The template task fails before any module runs, so no
interpreter pin is needed. Real's `_AnsibleLazyTemplateDict.items` repr is
stable, unlike the inherited C methods (`keys`, `append`, ...) whose repr
carries a per-run address; this case deliberately pins only `items`.

`expected.out` is real ansible-core 2.21.6.
