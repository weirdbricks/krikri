# 3680 - chained method on lookup() result parses scalar text as JSON

- Issue: https://github.com/weirdbricks/krikri/issues/3680

## What diverged

`lookup(...).upper()` passed the lookup's text through `parse_rendered`
before applying the method, so JSON-looking scalar text such as `true`
was re-typed as a Boolean. `.upper()` then missed and the re-typed value
was rendered/compared instead of the uppercased string. ansible-core
applies the method to the lookup's verbatim string, giving `TRUE`.

## What this case pins

`env.txt` sets `AUDIT_FOO=true` and `truefile.txt` contains `true`. The
issue's debug tasks render `TRUE` for both the env and file lookups, and
the two `when:` conditions pin the same expressions through the
hand-rolled conditional evaluator (where krikri skipped instead of
matching).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
