# 3760-quoted-alias-json-string

- Issue: https://github.com/weirdbricks/krikri/issues/3760
- Class: quoted JSON-looking string given to find's list options was
  decoded as an array instead of kept as one literal string member

## What this pins

`find` accepts `path:` as an alias of the canonical `paths:`. A free-form
k=v value (and any unmarked value reaching the plugin directly) is a
literal string in ansible-core: `check_type_list` only comma-splits it, so
`'["/tmp/krikri-issue-3760-no-such-dir"]'` is ONE path member that is not
a directory (warning, `matched: 0`), never a decoded array. krikri's
`FindPlugin#parse_list_param` used to run a legacy bracketed-JSON decode on
unmarked values and matched the decoded directory instead (`matched: 1`),
under both the alias and the canonical spelling. The fix drops that decode
(a whole-value template that resolves to a real list arrives natively
marked, so nothing needs it) and, per the issue's finding,
`BasePlugin#resolve_param_aliases!` now mirrors (or clears) the
`@quoted_string_params` marker from an alias key to its canonical key.
