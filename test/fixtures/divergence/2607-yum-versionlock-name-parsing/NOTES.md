# #2607 - yum_versionlock name/state argument handling

- Issue: https://github.com/weirdbricks/krikri/issues/2607
- Class: output gap (AnsibleModule argument_spec conversion /
  run_command expansion)

**What diverged.** community.general.yum_versionlock declares
`name` as `type=list, elements=str` (required) and `state` as
`type=str` with choices. krikri's plugin hand-parsed the demoted
wire text instead of mirroring `check_type_list`/`check_type_str`:

- a comma STRING was split AND trimmed (`"httpd, nginx"` became
  `["httpd", "nginx"]`, so the already-locked httpd was skipped and
  the task reported ok) where real keeps `" nginx"` verbatim and
  reports changed;
- an explicit `name: ""` became `[] of String` (unchanged, no yum
  add at all) where real's `check_type_list("")` is `[""]`, so it
  runs `yum versionlock add ""`;
- a literal JSON-looking STRING (`name: '["nginx"]'`) was
  JSON-parsed into `["nginx"]` (matched, unchanged) where real
  never parses it - it is one spec, passed to yum verbatim;
- a YAML list's members were comma-rejoined and re-split, so
  `"a,b"` became two specs and `" nginx"` lost its space;
- a nested-list member (`[3]`) reached Crystal's `File.match?`
  and crashed the plugin process ("unterminated character set")
  where Python's `fnmatch` treats the unclosed class as a literal
  and simply does not match;
- `~/...`/`$VAR` specs reached yum unexpanded, where real's
  `run_command` expands every argv element (the meta packages
  keep the unexpanded text).

The fix mirrors the dnf_versionlock sibling (#2619): the parser
seam that keeps yum/dnf/dnf_versionlock container `name`/`state`
values native now includes `yum_versionlock`, the plugin converts
through `non_string_param`/`non_string_member_list` exactly like
`check_type_list` (dict/None refuse with the "cannot be converted
to a list" wording, ahead of the choices check and the yum lookup,
in AnsibleModule's own order), matches with a Python-fnmatch
translation, and expands argv like `run_command` (with its
exec-failure shape for an unexecutable yum).

**Fixture.** Twelve localhost tasks behind a fake `yum` on the
task PATH whose `versionlock list` is a canned two-entry locklist:
the comma string, the empty string, the JSON-looking string, a
verbatim list, typed members, a nested list, tilde/dollar
expansion, the malformed-bracket crash shape, and the dict/null
name and numeric/null state refusals. `expected.out` was captured
from real ansible-core 2.21.6 + community.general (the installed
`yum_versionlock.py`) with `bin/krikri-capture-case`.

**Limit.** The fake yum's add/delete succeed silently and its
locklist is canned, so this pins the argument handling, matching
and reporting - not a real yum host's locklist mutation (the
`1712` live/cases.txt entry) or yum's own "# Added lock on"
timestamped writes (test/unit/yum_versionlock_test.cr).
