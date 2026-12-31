# 3843 - krikri-jinja engine literal path has no user-marker escape hook

- Issue: https://github.com/weirdbricks/krikri/issues/3843
- Engine: krikri-jinja v1.5.1 `literal_escape` hook (krikri #3855)
- Class: tier 1 (engine) - condition literal decoding

## What diverged

YAML dict keys are ingress-escaped (NUL becomes the `\uE000\uE000N` wire
token). A `when:` condition literal `d['\x00i:42']` is decoded by the
krikri-jinja engine lexer, which had no hook to marker-escape the decoded
literal, so it indexed with a raw NUL and missed the escaped key -> the
task was skipped. Real ansible matches the key and renders the task.

## What changed

Engine: `KrikriJinja.decode_literal` applies an optional host hook after
Python-escape decoding; the lexer's string-literal paths use it (krikri-jinja
v1.5.1). krikri wires `escape_decoded_user_text` in `KrikriJinjaFilters.register`.
The hand-rolled-evaluator side was fixed separately (escape_decoded_user_text
NUL escaping, 0.9.4470); this case covers the engine-routed operand (it
contains `:` and `[`, so defined_operand? routes it to the engine).
