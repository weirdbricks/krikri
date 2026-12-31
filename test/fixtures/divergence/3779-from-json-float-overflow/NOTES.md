# 3779 - `from_json` must parse float literals that overflow to infinity

- Issue: https://github.com/weirdbricks/krikri/issues/3779
- Modules: `debug` (templating), `from_json` filter
- Class: tier 1 (engine) - task failure where real succeeds

## What diverged

`{{ '1e999999' | from_json }}` failed the task here with
"The filter plugin 'ansible.builtin.from_json' failed: Expecting value:
line 1 column 1 (char 0)" where real ansible-core 2.21.6 parses the
payload to `inf` and prints `Infinity` (Python's `json.loads` accepts a
grammatically valid numeric literal whose value overflows double and
returns `inf`).

## Why

`Krikri::BigJson` left float tokens to Crystal's `JSON.parse`, which
raises "Invalid Float64" for an overflow (and for an underflow that
rounds to zero). The scanner now rewrites only a well-formed
out-of-range literal: overflow rides the existing non-finite sentinel
(restored to Float64 infinity, like the bare `Infinity` constant) and
underflow becomes the `0.0`/`-0.0` text Python returns. Malformed
tokens still fall through to `JSON.parse`'s own error.

## Capture note

`env.txt` pins `PYTHONWARNINGS=ignore` for this capture host's
cryptography DSA deprecation warning.

