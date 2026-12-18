# Issue #3042: wide template integer literal demoted to Float64

- issue: #3042
- repro: `{{ 9999999999999999999999 | reverse }}`
- divergence: real ansible fails the task with `'int' object is not iterable`;
  krikri treated the literal as a Float64 and rendered `1e+22`.

Jinja/Python integer literals are arbitrary precision. Crystal's `to_i64?`
overflow fell through to `to_f64?`, demoting the literal to a float before the
filter chain fallback ran. Wide decimal integer literals now become the same
bigint sentinel YAML wide integers use, so the filters see an int.

## Expected transcript

`expected.out` is real ansible-playbook 2.21.6's full transcript for this
directory, captured with:

    bin/krikri-capture-case test/fixtures/divergence/3042-wide-template-int-literal

Never regenerate it from krikri's own output.
