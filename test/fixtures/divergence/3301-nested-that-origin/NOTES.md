# 3301 - assert that: Origin matched a deeper-indented key

- Issue: https://github.com/weirdbricks/krikri/issues/3301
- Class: wrong Origin line/column - behaviour matched (task passed), position did not

## What diverged

`that_inline_value_position` scanned forward from the task's line with no
indentation check, so the surviving condition's Origin was matched against the
first `that:` line carrying the same text anywhere in the task. When a
task-level `vars:` mapping holds a nested `that:` key ahead of the task's own
`ansible.builtin.assert: that:` line, krikri reported the nested value's line
and column instead of the assert argument's.

The scan now requires the `that:` key to sit at the task's module-argument
indent (as well as stopping at the next task boundary), and computes the value
column from the matched key rather than a fixed five-character offset.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6, never hand-edited.
