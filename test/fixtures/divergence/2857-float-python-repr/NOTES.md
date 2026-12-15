# #2857 - a float renders as Python's repr, not Crystal's exponent spelling

- Issue: https://github.com/weirdbricks/krikri/issues/2857
- Diverged on krikri 0.9.3857 vs ansible-core 2.21.6

**What diverged.** `debug: msg="{{ 1e15 }}"` printed `1.0e+15` where real
prints `1000000000000000.0`, and `debug: msg="{{ 1e-5 }}"` printed `1.0e-5`
where real prints `1e-05`. `{{ 1.0/3 }}` already matched
(`0.3333333333333333`).

**Why.** In Python an `{{ expr }}` whose expression yields a float keeps the
float's own type, and both the value's `str()` and JSON's dump of it are
`repr(float)`: plain decimal with a trailing `.0` for anything in
[1e-4, 1e16), exponent form with a signed at-least-two-digit exponent
outside that window. Crystal's `Float64#to_s` switches to exponent form
earlier (1e15) and writes `1.0e-5` instead of `1e-05`, and that text leaked
out of both the string-interpolation formatter and the result dump, which
serializes native floats.

**Fix.** The string formatter now delegates to krikri-jinja's `format_float`
(the engine's own Python repr, already reached through `| string`), and the
result dumps (pretty, compact, and the `-v` one-liner) write floats through
`PyDump.py_float_repr`, which now produces repr's spelling for finite
values.

**Fixture.** The issue's repro values, plus mixed text around a float and a
float held in a play variable, so both the native result dump and the
interpolated string are pinned.
