# 3810 - pow ignores the y keyword and reads x instead

- Issue: https://github.com/weirdbricks/krikri/issues/3810
- Class: filter keyword mismatch (split from the #3669 audit sweep, no role)

## What diverged

ansible's `pow` filter is `mathstuff.power(x, y)`: the piped value is `x` and
the second parameter is the keyword `y`. krikri's registration read the
keyword `x` for the exponent instead, so `{{ 2 | pow(y=3) }}` fell through to
the default exponent 0 and printed `1.0` where real ansible prints `8.0`.

## Fixture

The issue's minimal playbook verbatim: a `debug` task templating
`{{ 2 | pow(y=3) }}`. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (env.txt drops this
box's CryptographyDeprecationWarning capture noise).
