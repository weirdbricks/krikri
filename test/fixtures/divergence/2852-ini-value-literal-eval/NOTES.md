# #2852 - INI inventory values are not run through literal_eval

- Issue: https://github.com/weirdbricks/krikri/issues/2852
- Class: inventory parse (INI value typing)

**What diverged.** Real's ini plugin hands every `key=value` value to
Python's `ast.literal_eval` (plugins/inventory/ini.py's `_parse_value`) and
keeps the raw text only when that raises. krikri recognised a quoted string,
`True`/`False`/`None`, a decimal int/float and a `[...]`/`{...}` container,
and treated everything else as text, so a real inventory's hex/binary ints,
escaped string values and one-element tuples silently arrived as strings:

| value | real (2.21.6) | krikri before |
| --- | --- | --- |
| `x=1 # trailing` | int `1` | `"1 # trailing"` |
| `y="a # b"` | `"a # b"` | `"a # b"` |
| `esc="a\tb"` | a TAB | `"a\tb"` (backslash, t) |
| `hex=0x10` | int `16` | `"0x10"` |
| `bin=0b101` | int `5` | `"0b101"` |
| `tuple=(1,2)` | `[1, 2]` | `"(1,2)"` |
| `bytesv=b'x'` | `"x"` | `"b'x'"` |
| `setv={1,2}` | `[1, 2]` | `"{1,2}"` |
| `oneset={7}` | `[7]` | `"{7}"` |
| `emptyset=set()` | `[]` | `"set()"` |

The inline comment is not a separate preprocessing step in real: Python's
tokenizer ends the line at a `#` that is outside a string literal, so the
comment is invisible to `literal_eval` while the ORIGINAL text (comment
included) is what stays when the value is no literal at all. krikri's
`parse_value` now strips the comment for the parse only, and
`PythonLiteralParser` implements literal_eval's literal shapes (bases,
underscores, signs, escapes, r/b/u string prefixes, tuples and sets coerced
to lists, dicts). A tuple or a set is a list because real's ini plugin
coerces both in `_parse_recursive_coerce_types_and_tag`; `{...}` is told
from a dict by whether its first element is followed by a colon, and
`set()` is the only call literal_eval accepts (the empty set - `{}` is the
empty dict). A set's written order is kept, which is the reproducible half
of real's behavior: CPython iterates small ints in value order, while a
set of strings varies per process under hash randomization.

**Fixture.** `inventory.ini` is the issue's own `[web]`/`[web:vars]`/
`[all:vars]` inventory verbatim, with the issue's `setv={1,2}` plus a
one-element set and the empty `set()` since those are the shapes that tell
a set from a dict; the playbook just prints each value with its type, since
a wrong type is invisible in a plain `debug`.
`env.txt` pins `PYTHONWARNINGS=ignore` for this box's capture-machine
cryptography warning (same as 2714/2738).
