# 3802 - `from_json` parses a bare minus after an exponent hint as a bigint string

- Issue: https://github.com/weirdbricks/krikri/issues/3802
- Modules: `debug` (templating), `from_json` filter
- Class: tier 1 (engine) - parse refusal where real fails, success where real refuses

## What diverged

`'{"a": -, "b": 1e2}' | from_json` under `debug: msg:` succeeded here with
`"a"` carrying the bigint sentinel string (`\uE000\uE001bigint:-` rendered
invisibly), where real ansible-core 2.21.6 fails the task with
"The filter plugin 'ansible.builtin.from_json' failed: Expecting value:
line 1 column 7 (char 6)" - CPython's scanner refuses the bare `-` because
no digit follows it.

## Why

`BigJson.quote_wide_ints`'s rewrite scan is triggered by the document's
`1e2` exponent hint, and its scanner treated every `-` as the start of a
number token: `rewrite_number` consumed the minus, found no digits, and
wrapped the "-" digits into the bigint sentinel string, turning the invalid
document into a valid one. The scan now only rewrites a `-` that is
followed by a digit; a lone minus passes through verbatim so `JSON.parse`
rejects it and `PyJson.from_json_error` reports CPython's own
"Expecting value: line 1 column 7 (char 6)" wording.

Split from #3706; the sibling number-parsing aspects (#3801 lone
surrogates, #3853 RAW invalid-UTF-8 bytes) are separate root causes and
untouched here.