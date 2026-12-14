# #2728 - INI inventory line validation (host patterns, pending groups)

- Issue: https://github.com/weirdbricks/krikri/issues/2728
- Class: inventory source validation (INI plugin)

**What diverged.** Real's ini plugin validates each line and rejects the
whole source (a per-plugin warning block plus the source-level warning);
krikri accepted all five shapes, inventing hosts/groups:

- `web1 foo` -> `Expected key=value host variable assignment, got: foo`
  (krikri already raised this one; only the warning shape differed).
- `[web:children]` + a child `missing` never declared ->
  `Section [web:children] includes undefined group 'missing'.`
- `web1:` -> `Invalid host pattern 'web1:' supplied, ending in ':' is not
  allowed, this character is reserved to provide a port.`
- `[gone:vars]` with no `[gone]` -> `Section [gone:vars] not valid for
  undefined group 'gone'.`
- `---` as a host line -> `Invalid host pattern '---' supplied, '---' is
  normally a sign this is a YAML file.`

**Root cause.** `parse_child_line` called `get_or_create_group` for every
child instead of queueing an undeclared reference, so an undefined child
looked declared and `[gone:vars]` on its own declared `gone` silently; and
`parse_host_line` had no `:`-suffix or `---` check.

**Fix.** `parse_ini` keeps real's `pending_declarations` map in insertion
order: a `[group:vars]` header or a child line records the dependency, a
later `[group]`/`[group:children]` resolves it (so a child declared later
in the file stays legal), and whatever is still pending rejects the source
with real's first error. `parse_host_line` applies real's
`_expand_hostpattern` overrides for the `:` suffix and `---`.

**Partial state.** Real does not roll a failed source back: hosts and
groups declared before the bad line stay in the inventory (a failed
`[a]` + `[a:children] missing` source still leaves host `a1` and group `a`
behind, live-verified against 2.21.6). krikri's ini failure now carries its
partially built inventory and the caller merges it, so the groups this
transcript reports (`gone` from the rejected `[gone:vars]` source) match.

**This case.** The harness's `-i inventory.ini` is the issue's `web1:`
repro; `flags.txt` adds the other four triggers as further `-i` sources
(`varassign.ini`, `childmissing.ini`, `varsundefined.ini`, `dashes.ini`)
plus `childlater.ini`, whose `[web:children] later` child IS declared later
and so must stay legal - it supplies the run's hosts and proves the fix
does not over-reject. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`; `env.txt` silences this capture
machine's own cryptography deprecation warning, which krikri cannot emit
(see the corpus README).
