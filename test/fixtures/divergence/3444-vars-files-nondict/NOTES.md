# 3444 (remaining) - non-dict vars_files entry and relative assemble dest

- Issue: https://github.com/weirdbricks/krikri/issues/3444
- Class: real failure hidden by a fallback - krikri ran on past the refusal

## What diverged

A `vars_files:` entry whose top level is neither a mapping nor a list of
mappings (a list of scalars, a bare scalar) refuses the whole run while
finalizing the play - rc=4, the "Invalid variable file contents." block with
its Origin and the help text, before any PLAY output. Krikri skipped such a
file silently (the runtime loader only merged mappings), so the play ran
with every name it defines undefined.

The same check now also refuses a bad-YAML literal vars_files entry at
parse time with the same render real prints (previously that refusal only
fired on the runtime path for fact-templated paths).

A list of mappings is valid and merges in order.

The `assemble:` task never reaches the module in this case (the vars_files
refusal ends the run first); the relative-dest assemble behaviour is pinned
by integration specs instead: `dest: ./out.txt` succeeds, while the bare
`dest: out.txt` is ansible's `[Errno 2] No such file or directory: b''`
module failure after the content lands.
