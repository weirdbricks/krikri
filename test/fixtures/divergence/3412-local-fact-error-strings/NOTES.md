# #3412 - local fact file error strings and ini parsing diverge from ansible-core 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/3412
- Found by: the #3315 code-quality audit of `src/krikri/plugin_helpers/facts_gatherer.cr`
  (`parse_local_fact` / `gather_local_facts`), cross-checked against
  `module_utils/facts/system/local.py` on the pinned 2.21.6.

**What diverged.** Four things, all fixed to live-verified 2.21.6 behavior:

1. Ini option values now get configparser's `BasicInterpolation` applied on
   read: `%%` unescapes to `%`, `%(key)s` substitutes from the same section
   (option names lowercased like `optionxform`), and a bare `%` or a
   missing/malformed `%(...)s` reference fails the option with
   configparser's exact error strings.
2. A per-option interpolation failure stores the
   `error loading facts as ini - please check content: <fn> (<ex>)` string
   when the failing option is the last one read; when an option after it
   reads fine, real's handler crashes the collector with a TypeError and
   `ansible_local` is omitted from the facts entirely (its own replay case,
   `3412-local-fact-interpolation-crash`).
3. A non-executable fact file that is not valid UTF-8 reads back as empty
   content (real reads it strict and swallows the error), so its fact is
   `{}` - local.py's "output ... was not utf-8" branch is unreachable on
   Python 3. Empty/whitespace/comment-only files are `{}` for the same
   reason (configparser accepts zero sections).
4. Every dict inside `ansible_local` is emitted with sorted keys, matching
   the module's `jsonify(sort_keys=True)` - real sorts even JSON fact keys.
   The collector's `module.warn` texts ride the result's `warnings` list.

The script-failure `err:` text was already correct (the unit pin's empty
`err:` was a fixture whose script wrote no stderr); it is pinned with
stderr content now. `expected.out` was captured from real ansible-core
2.21.6 via `bin/krikri-capture-case` (`env.txt` silences this host's
cryptography import warning, as in #3393).
