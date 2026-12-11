# #2647 - replace's `^` also matches after a trailing newline

- Issue: https://github.com/weirdbricks/krikri/issues/2647
- Module: `ansible.builtin.replace`
- Class: output + state gap (`regexp: '^'` against a newline-terminated file)

## What diverged

`replace` compiles `regexp:` with `re.MULTILINE`. CPython's engine
(`SRE_AT_BEGINNING_LINE`) treats `^` as matching at offset 0 **and after
every newline, a trailing one included** - the file's empty last line is a
line start. PCRE2 documents its multiline circumflex as matching "after any
*internal* newline", so Crystal's `Regex#scan`/`#gsub` find one match fewer:

```
 real:   "msg": "3 replacements made", after "> alpha\n> beta\n> "
 krikri: "msg": "2 replacements made", after "> alpha\n> beta\n"
```

The same split hits `^x?$` / `^.*$` / `^\s*$` over a newline-terminated file
(each loses the empty match at the end). Found by this issue's replace parity
review against ansible-core 2.21.6, on a hand-written matrix replayed through
the kpg-playbook podman pair; the fix translates a multiline `^` into
`(?:(?<=\n)|\A)`, which is exactly SRE's rule and adds no capture group.

`$` needs no rewrite: PCRE2's multiline `$` already matches both before every
newline and at end-of-subject, which is Python's `SRE_AT_END_LINE`.

## Fixture

`lines.txt` is not committed - the case's own `check_mode: false` copy seeds
it with an explicit `mode: '0644'`, so the transcript does not encode the
recording host's umask. The case runs under `--diff` (flags.txt) so the
registered result's `diff` payload pins the full `after` text, and reads the
file back with `cat` because the marker on the empty last line is invisible
in the printed hunk.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
