# #3412 - a failed ini option followed by one that parses kills the whole local-fact collector

- Issue: https://github.com/weirdbricks/krikri/issues/3412
- Found by: the #3315 code-quality audit of `src/krikri/plugin_helpers/facts_gatherer.cr`.

**What diverged.** For an ini fact file whose option value fails
configparser's `BasicInterpolation` (here `bad=100%`, a bare `%`) real's
per-option error handler replaces the fact dict with the error string and
`continue`s - so the NEXT option's `fact[sect][opt] = val` assignment
raises TypeError, the exception escapes `LocalFactCollector.collect()`, and
`ansible_local` is omitted from the gathered facts entirely (the debug of
`gathered.ansible_facts.ansible_local` fails with "'dict' object has no
attribute 'ansible_local'" while the collector's own warning still prints).
Krikri used to parse the value as the literal string, keeping
`ansible_local` defined. The companion case
`3412-local-fact-error-strings` pins the error-string and interpolation
behavior; `expected.out` here was captured from real ansible-core 2.21.6
via `bin/krikri-capture-case` (rc 2 recorded in `exit_code.txt`).
