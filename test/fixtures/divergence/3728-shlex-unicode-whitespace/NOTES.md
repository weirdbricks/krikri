# Shell.shlex_split splits on Unicode whitespace

- issue: #3728
- role: (none; minimal copy `validate:` repro from the issue)
- task: validate nbsp whitespace
- divergence: krikri split `a\u00a0b` on the NBSP into two argv elements, while Python `shlex` (and so real ansible) keeps it as one token.

Real ansible-core 2.21.6 passes `a\u00a0b` as one argument to the validator;
krikri's `Shell.shlex_split` used Crystal `Char#whitespace?`, which includes
Unicode White_Space (NBSP, VT, FF and others) where Python `shlex` splits only
on ASCII space, tab, CR and LF.

The task is the issue's `copy` `validate:` repro, with `dest` moved into the
case's scratch directory so the case does not write to `/tmp` and the validator
printing the argument count and first argument instead of `"$@"` so the staged
temp path's normalizer cannot swallow the adjacent output line. `src.txt` is
the copy source; the validator fails before the copy completes.
