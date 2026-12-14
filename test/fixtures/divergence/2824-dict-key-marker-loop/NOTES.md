# #2824 - iterating a mapping with non-string YAML keys leaks the key marker

- Issue: https://github.com/weirdbricks/krikri/issues/2824

**What diverged.** #2801 kept a YAML mapping's unquoted int/bool/None/float
scalar keys typed by encoding them with krikri-jinja's non-string-key marker
(`\0i:1`, `\0b:true`, `\0n`, `\0f:1.5`). Lookups, `dict2items`, `keys()`, the
display path and the JSON/YAML dumps decode that marker, but an operation that
ITERATES a mapping hands its keys out as plain values and the engine's
iteration surface does not decode them. Real ansible's iteration yields the
Python key, so `{% for k in d %}{{ k }}{% endfor %}` rendered
`\0i:1,\0b:true,` where real rendered `1,True,`, `d | list` reported the keys
as strings, `d | list | join('-')` joined the marker text, `d | dictsort` and
`dictsort | first` reported marker-encoded string keys instead of typed pairs,
and the same marker leaked into a rendered `.j2` template.

**Fix.** krikri-jinja's iteration yields marked key strings (the engine shard is
out of this repo's edit scope), so the repo-side decode now also runs where an
iteration result crosses back:

- `JinjaRenderer`'s structured-evaluation junction decodes a marked key that
  reached a result as a VALUE (list, dictsort pairs, nested containers,
  `when:` operands), the same decode `keys()`/`dict2items` already do.
- The engine's output finalize (`ansible_finalize`, shared by task params,
  block tags and `.j2` template files) decodes marked values and marker text
  embedded in a rendered string (`d | list | join`, `{% for %}` bodies
  concatenating keys), so every `{{ }}` output node yields the Python scalar
  the way real's finalization does. Decoding before the render records its
  chunk keeps a native-typed single-chunk render's type.
- A None key renders as empty text, which is what Jinja's output finalize does
  for `None`; `d | list` still reports Python's `null` in a native list.

**Residual engine limit.** The decode happens where a value crosses back into
the repo, so an expression that CONSUMES the iterated key inside the template
engine still sees the marker text (`{{ d | list == [1, 2] }}`, arithmetic on
`k`). Reproducing real there needs the engine to decode keys at its iteration
sites (`Evaluator#render_for`, `to_iterable`, the `list`/`dictsort` filters),
which is a krikri-jinja change, not a repo-side one.

**Fixture.** Pins `list`, `{% for %}` (plain and through `join`),
`keys() | first`, `dictsort` and `dictsort | first` over int keys, plus bool,
float and None keys, a nested int key and `dict2items`' `key` field.
`expected.out` is real ansible-core 2.21.6.
