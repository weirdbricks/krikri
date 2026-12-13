# #2552 - dpkg_selections check_rc, probe and expansion parity

- Issue: https://github.com/weirdbricks/krikri/issues/2552
- Class: output gap (module run_command handling)

**What diverged.** ansible-core's `dpkg_selections.py` resolves
`dpkg` with `get_bin_path(required=True)`, forces a parsable locale
(`get_best_parsable_locale`: LANG/LC_ALL/LC_MESSAGES/LC_CTYPE/
LANGUAGE) on every `run_command`, reads the current selection from
`dpkg --get-selections <name>` run with `check_rc=True`, fails
missing packages only when that command SUCCEEDED with
"no packages found matching" on stderr (real dpkg exits 0 there),
takes `out.split()[1]` (an IndexError on a one-field line), and feeds
`--set-selections` the literal `"<name> <selection>\n"` on stdin,
also under `check_rc=True`. krikri instead probed existence with a
separate `dpkg-query -W` (which masked the real failure behind its
own "Failed to find package ..." wording on every error path and
wrongly failed packages dpkg had a selection record for but no
installed entry), discarded `--get-selections` stderr/rc, crashed
nothing on a one-field answer (it took `.last` and reported
"not present" instead of the crash wrapper), fed stdin through
`echo ... | dpkg` with no newline guarantee, never expanded
`$VAR`/`~` in the package name (real's `run_command` expands every
argv element, so `name: "$KRIKRI_CASE_PKG"` queried the expanded
name while `--set-selections` still received the literal text), and
wrapped `--set-selections` failures as "failed to set selection: ..."
instead of run_command's check_rc shape (msg = sanitised stderr,
plus cmd/rc/stdout/stderr and the derived *_lines).

The fix mirrors the python module: `dpkg-query` is gone, a non-zero
get/set exit returns the check_rc failure (cmd through
`RunCommandFailure.clean_args`, i.e. shlex quoting, so a dict/list
name's repr quotes like Python's), the missing-package failure
fires only on rc==0 with the marker on stderr, an empty stdout is
"not present", a one-field stdout is the "list index out of range"
crash wrapper, name expansion happens for `--get-selections` only
(stdin stays literal), and the forced-locale env prefixes both
dpkg invocations. Fake `dpkg` here exits 1 for unknown packages
(unlike real dpkg's rc=0) precisely to pin the check_rc shape; the
rc==0 missing-package path is pinned against a real dpkg host by
the live-verified check in `test/integration/dpkg_selections_test.cr`
("still reports the missing-package failure when dpkg is installed")
and needs no `live/cases.txt` entry beyond that - a corpus replay
may never mutate a real host's dpkg database, and an unknown-package
lookup does not mutate anything, so neither forces a live case.

**Fixture.** Fourteen localhost tasks behind a fake `dpkg` on the
task PATH: missing name, null name (the empty package), null and
numeric selection, numeric/dict/list names (each a check_rc
failure), list/bool selections, an rc=1 unknown package, an
empty-stdout "not present" change, the one-field crash wrapper,
`$VAR` expansion (get expanded, stdin literal), and an rc=3
`--set-selections` failure. `expected.out` was captured from real
ansible-core 2.21.6 (`bin/krikri-capture-case`) - the installed
`dpkg_selections.py`.
