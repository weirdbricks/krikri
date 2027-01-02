# #3987 - template: empty start-delimiter remap corrupts {% raw %} bodies

- Issue: https://github.com/weirdbricks/krikri/issues/3987
- Class: templating divergence in `remap_empty_start_delimiters`

**What diverged.** `remap_empty_start_delimiters` re-lexed the whole template
for an empty start delimiter, including `{% raw %}` bodies. Real Jinja's raw
state consumes the body literally until `{% endraw %}` without consulting the
root alternation: with `comment_start_string: ''`, `a#}b` stays literal, while
krikri injected its sentinel pair around `#}`. With
`variable_start_string: ''`, real still matches the empty opener at EOF after
the raw block, failing `unexpected 'end of template'`, while krikri succeeded
with sentinel bytes in the output.

**Fix.** The remap pass now copies a raw block verbatim from `{% raw %}` through
its matching `endraw`, and emits the dangling empty variable/block opener at
EOF so Jinja's own parse failure is reproduced.

**Fixture.** Both repro templates from the issue, run through the `template`
module against localhost. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
