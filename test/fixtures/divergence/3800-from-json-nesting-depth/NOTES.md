# 3800 - `from_json` must parse deeply nested valid JSON

- Issue: https://github.com/weirdbricks/krikri/issues/3800
- Modules: `debug` (templating), `from_json` filter
- Class: tier 1 (engine) - task failure where real succeeds

## What diverged

`(('[' * 513) + (']' * 513)) | from_json` failed the task here with
"The filter plugin 'ansible.builtin.from_json' failed: Expecting value:
line 1 column 1 (char 0)" where real ansible-core 2.21.6 parses the
513-deep array and runs the task.

## Why

Crystal's `JSON::Parser` caps nesting at 512 by default and raised
"Nesting of 513 is too deep", which `FilterCore.from_json`'s bare rescue
rewrote through `PyJson.error_message` as a JSON syntax error. CPython's
`json.loads` accepts up to 9998 nested containers before `RecursionError`;
`Krikri::BigJson.parse` now sets the parser's limit to 9998 and surfaces
a nesting overflow as its own `NestingTooDeepError` instead of a bogus
syntax error.

## Capture note

`env.txt` pins `PYTHONWARNINGS=ignore` for this capture host's
cryptography DSA deprecation warning.
