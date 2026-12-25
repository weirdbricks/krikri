# #3530 - escaped quote inside a bracket key

- Issue: https://github.com/weirdbricks/krikri/issues/3530
- Class: output gap (escaped quote ended a quoted literal early, so the
  `]` inside the key closed the subscript)

## What diverged

Several parallel quote scanners closed a quoted literal at an escaped
quote (`quote = nil if char == q` without skipping the backslash), so
`s["a\"]b"]` was read as `s["a\"]` plus trailing text. Real
ansible-core 2.21.6 with `s: "xyz"` renders
`{{ s["a\"]b"] | default("D") }}` as `"D"` (the missing key is an
Undefined the default consumes); krikri failed with
"object of type 'str' has no attribute 'a\'". `{{ d["a\"]b"] }}` should
report `object of type 'dict' has no attribute 'a\\"]b'`; krikri reported
`'d' is undefined` because the dict-chain walker's `[^\[\]]+` token
regex and `PLAIN_CHAIN_SHAPE` stopped at the `]` inside the key. All
listed scanners now route quote state through the one shared
escape-aware `VariableSubstitutor::QuoteScanState`, and the chain
shape/token regexes consume escaped quotes whole.

## Case

`playbook.yml` exercises an escaped quote before `]`, `|`, `+`, `)`
(a call argument), `,` (a dict key) and ` if `/` else ` (a ternary),
plus the dict-subscript miss wording. The lookup("vars", "d") variant
is covered by unit tests. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
