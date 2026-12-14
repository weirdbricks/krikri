# #2717 - YAML inventory shorthands and null groups

- Issue: https://github.com/weirdbricks/krikri/issues/2717
- Class: inventory parse (yaml inventory plugin)

**What diverged.** Real's yaml inventory plugin normalises a section given as
a bare string into its one-entry form (`hosts: web1` is `{web1: null}`,
`children: extra` is `{extra: null}`, `vars: hello` is `{hello: null}`), and a
group whose definition is null is still a DECLARED, empty group. krikri
required every section to be a mapping and dropped every non-mapping group
definition, so `web1` was never declared, `web` stayed empty, and
`emptygroup` did not exist.

**Fixture.** The issue's own inventory file, supplied as a second `-i` through
`flags.txt` (the harness always passes its default `-i localhost,` first),
plus a play on localhost that inspects `groups`/`hostvars` from the outside.
`expected.out` was captured from real ansible-core 2.21.6.

**Also covered by the fix** (all real parse errors the old parser silently
accepted): a non-string host key (`123:` -> `Host pattern 123 must be a
string...`), a list section (`children: [web]` / `hosts: [h1]` ->
`Invalid "children" entry ... requires a dictionary`), and a host var value
that is not a mapping (`hosts: {h1: "oops"}` -> `Invalid data from file,
expected dictionary`). Those refuse the WHOLE source, so they are asserted by
the existing inventory parser unit tests rather than pinned in a transcript
here.
