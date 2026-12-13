# #2582 - tempfile's prefix/suffix rejection printed the raw value, not its
# Python repr()

- Issue: https://github.com/weirdbricks/krikri/issues/2582
- Task: ansible.builtin.tempfile with a `prefix:`/`suffix:` that holds a path
  separator plus a control character, a backslash, or a quote

**What diverged.** ansible-core 2.21's gate builds its message with
`f"prefix must be a valid file name component, got {prefix!r}"`, i.e. Python's
repr() of the string: single quotes unless the value itself holds a `'` and no
`"` (then double quotes), backslashes doubled, `\n`/`\r`/`\t` and other control
characters escaped. krikri interpolated the raw value inside hand-written
single quotes, so a prefix holding a newline split the message across two
lines, a backslash lost its doubling, and a value with a single quote produced
`got 'a'b/c'` where real prints `got "a'b/c"` (or `'a"b\'c/d'` when both quote
styles occur).

Nothing is created on this path, so the whole transcript is deterministic -
no random name to mask.
