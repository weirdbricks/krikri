# 3471 - with_file: missing file reports the file lookup's own failure

- Issue: https://github.com/weirdbricks/krikri/issues/3471
- Class: wrong error shape - behaviour matched (task fails), text did not

## What the issue raised

`resolve_with_file` in executor_loops.cr read each entry itself and, on
`File::Error`, raised `WhenEvaluationError("Unable to access the file
'<path>': not found")`. Real ansible runs `with_file:` through the file
lookup plugin, so the failure is that plugin's bare message inside the
usual lookup [ERROR] block, with no "Task failed:" chain.

## What real does

Probed against ansible-core 2.21.6 (connection local):

- `with_file: /nonexistent3471.txt` fails with
  `The lookup plugin 'file' failed: Unable to access the file
  '/nonexistent3471.txt': File not found. Use -vvvvv to see paths
  searched.` under `Origin: <unknown>` + `invoke_lookup()`.
- `with_file: "{{ badlist }}"` where badlist is the string `[not json`
  fails identically for the path `[not json` - the term is handed to
  the lookup as one path, not parsed as JSON first.
- An existing file still reads its (chomped) content into `item`.

## What krikri does

`resolve_with_file` now raises `LoopLookupError` with the file lookup's
own message, which the loop-resolution call sites already render as
real's bare lookup block. The three lenient
`(JSON.parse(...) rescue nil)` modifier rescues at the with_file,
with_dict and with_nested sites became `try_parse_json_array` /
`try_parse_json_object` helpers that rescue only
`JSON::ParseException | ArgumentError` (what the stdlib parser raises
for malformed or invalid-encoding text), so a programming error there
no longer hides behind a nil.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6 (`PYTHONWARNINGS=ignore`), never hand-edited.
