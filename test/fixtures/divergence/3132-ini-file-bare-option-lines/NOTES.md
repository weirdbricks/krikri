# #3132 - ini_file ignores bare option lines real matches and removes

- Issue: https://github.com/weirdbricks/krikri/issues/3132
- Class: tier-1 behaviour - bare option lines (`option` or `; option`, no
  `=`) are matched by community.general's `match_opt` via its `(=|$)`
  terminator; krikri only used the bare-line pattern inside the
  allow_no_value no-values branch, so the default exclusive present path
  missed them and reported ok or appended a duplicate.

**Fix.** `plugins/ini_file.cr` now ports community.general 12.5.0's
`match_opt`/`match_active_opt` and `do_ini` line passes directly: the
first pass claims lines by group 8 value (empty for a bare line), the
exclusive override/cleanup passes rewrite/delete unclaimed matches, and
the absent pass uses `match_active_opt` (which also accepts bare active
lines). allow_no_value's empty-value rewrite and second-match rewrite were
aligned with the same algorithm.

**Fixture.** The php.ini task from the issue verbatim (dest scratch-adapted)
plus the same root cause's bare active, empty-value, absent and
allow_no_value variants. `env.txt`/`envcoll` pin the 12.5.0 release's
`ini_file.py` (the controller's bundled copy is 13.5.1). `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
