# 2742 - the file lookup ignores rstrip/lstrip and strips only one newline

- Issue: https://github.com/weirdbricks/krikri/issues/2742

## What diverged

`ansible.builtin.file` declares `rstrip` (default `True`) and `lstrip`
(default `False`) and applies them to the decoded text, so the default answer
has all trailing whitespace removed. krikri `chomp`ed a single newline and
ignored both options, so a file ending in a blank line or trailing spaces kept
that text, and `rstrip=false`/`lstrip=true` did nothing.

## What this case pins

`pads.txt` is `"  padded  \n\n"`. The three debug tasks pin the default,
`rstrip=false` and `lstrip=true` outcomes, and the `command:` task pins the
same lookup through the hand-rolled evaluator path (a task argument rather
than a `| to_json` template).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
