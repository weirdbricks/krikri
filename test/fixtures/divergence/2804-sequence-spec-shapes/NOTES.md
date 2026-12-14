# #2804 - with_sequence: parses an unquoted YAML int and hex numbers differently

- Issue: https://github.com/weirdbricks/krikri/issues/2804
- Follow-up to #2798 (the loop source shares the sequence lookup's parsing)

**What diverged.** `with_sequence:` is the sequence lookup plugin invoked
through a query(), so ansible-core 2.21.6 resolves the term during task
finalization. The plugin's `SHORTCUT.match(term)` needs TEXT, and its
shortcut regex `NUM = (0?x?[0-9a-f]+)` accepts hex-looking text that its
config layer then parses with Python's `Decimal` grammar:

- `with_sequence: 5` is a tagged YAML int, not text: real fails the task with
  `unknown error parsing with_sequence arguments: 5. Error was: expected
  string or bytes-like object, got '_AnsibleTaggedInt'`. krikri iterated 1..5.
- The same applies per element of a YAML list source (`[1, 3]` fails on `1`)
  and to a mapping (`{start: 1, end: 3}` is `_AnsibleLazyTemplateDict`).
- `0x10` / `0x10-12` match the shortcut but `Decimal` refuses them, so the
  task fails with `Config 'end' ... has an invalid value: Invalid value
  provided for 'integer': '0x10'` (`'start'` for the range form). krikri
  either iterated one bogus item or silently produced `["1"]`.
- `0x0f00` in the key=value form is refused the same way; krikri parsed it
  as 0.
- Leading zeros are DECIMAL to `Decimal`: `010-012` is ten through twelve,
  not octal (krikri's `.to_i` happened to agree).
- A negative number is not in `NUM`, so `-3--1` reaches `parse_kv` as a
  free-form argument and is refused with `unrecognized arguments to
  with_sequence: ['_raw_params']`; only the key=value form takes negatives
  (`start=-3 end=-1` works).

The parser also auto-negated the stride of a descending range, so `3-1`
iterated 3, 2, 1 where real fails with `to count backwards make stride
negative`, and `count=` with a negative stride produced one item per count
where real's `generate_sequence` walks one past the computed end (count=3
stride=-1 is FIVE items in real).

**Fix.** `LookupPlugins` now owns the plugin's term grammar end to end (the
shortcut regex with the hex-digit `NUM`, `parse_kv`-equivalent tokenizing and
unquoting, the config layer's Decimal integer coercion, `sanity_check`, and
`generate_sequence`). The `with_sequence:` loop source runs that same code at
execution time: a non-text term is carried from the parse as the plugin's
already-worded TypeError (so the task fails with the lookup's two-record
`[ERROR]` block), and every other spec is parsed per host like real.

**Case.** Every shape above plus the working controls: quoted `5`, `010-012`,
`2-10/2`, `4:host%02d`, `count=3`, `count=0` (an empty sequence, task
skipped), `start=-3 end=-1`, and a list of two ranges. Real's message for a
shortcut with BOTH sides invalid (`0x10-0x12`, the issue's own repro) names
`start` or `end` depending on Python's per-process frozenset iteration order,
so the recorded shapes keep one invalid side each and the transcript stays
byte-reproducible; the two-sided form fails identically either way.

`expected.out` is real ansible-core 2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/2804-sequence-spec-shapes`.
