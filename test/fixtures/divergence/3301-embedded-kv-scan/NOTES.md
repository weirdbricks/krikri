# 3301 - embedded key= in a folded k=v args scalar

- Issue: https://github.com/weirdbricks/krikri/issues/3301
- Class: wrong Origin column - behaviour matched (task fails), position did not

## What diverged

`locate_param_key_position` scanned the folded k=v line with a single
first-occurrence `line.index("#{key}=")`. With `xpath=1 path={{ novar }}`,
the first `path=` hit sits inside `xpath=`, so the whole-token guard
rejected it and the branch gave up instead of trying the next occurrence.
krikri then fell back to the module-key column (7); real ansible pins the
innermost Origin at the string's own start (the first non-space character
of the folded line, column 9).

The scan now uses `index_key_equals`, which walks past embedded hits to
the whole-token occurrence.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6, never hand-edited.
