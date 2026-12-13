# 2743 - a lookup drops every term after the first and ignores wantlist=True

- Issue: https://github.com/weirdbricks/krikri/issues/2743

## What diverged

A lookup plugin receives a sequence of terms and returns one result per term.
ansible-core hands that sequence back for `query()`/`wantlist=True` and
comma-joins it for a plain `lookup()`. krikri's file/env/pipe/template/vars
arms read only `terms[0]` and always returned a bare scalar: extra terms were
silently dropped and `wantlist=True` was not a list.

## What this case pins

Every arm the audit found broken: file (lookup/query/wantlist), env (two
terms, wantlist), template and pipe (two terms), vars (lookup/query), and the
same file lookup through the hand-rolled evaluator path (a command argument,
which renders real's Python list repr). `env.txt` supplies the two variables
the env lookups read, so the transcript does not depend on the runner's
environment.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
