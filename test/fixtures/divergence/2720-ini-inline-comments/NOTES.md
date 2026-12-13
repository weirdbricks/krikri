# #2720 - INI inline `#` comments are stripped before host vars are parsed

- Issue: https://github.com/weirdbricks/krikri/issues/2720
- Class: inventory parse (INI host line / section / children comments)

**What diverged.** Real's INI plugin shlex-splits host lines with comments on,
so an unquoted `#` (whitespace before it or not) ends the variables on the
line; krikri had no comment mode and kept `baz=qux` / `c=1` as real host
vars. Section and children lines have their own trailing-comment rules.

**Verified rules (ansible-core 2.21.6).**

| line | real |
| --- | --- |
| `web1 foo=bar #note baz=qux` | `foo: "bar"` only |
| `web4 a=b#c` | `a: "b"` (no whitespace needed) |
| `web5 q="a # b"` | `q: "a # b"` (quoted) |
| `web6 q='a # b'` | `q: "a # b"` (quoted) |
| `web7 x=1 ; y=2` | parse error: `;` is not an inline comment |
| `[web:vars]` `gv=one # var comment` | `gv: "one # var comment"` (NOT stripped) |
| `[web] # comment`, `[web:vars] # comment` | header parsed |
| `kid # comment` in `[web:children]` | child group `kid` |
| `kid2#nospace` in `[web:children]` | child group `kid2#nospace` |

Only `#` at the start of a line makes `;`/`#` comment markers for the INI
plugin; inline `;` is a stray token and therefore an error.

**Fixture.** The issue's repro plus the section/children/`:vars` shapes above.
`expected.out` was captured from real ansible-core 2.21.6; it lists `k1` in
`web` and shows `web1` without `baz`, `web2` without `c`, and `gv` keeping
its comment text.
