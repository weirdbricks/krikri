# #3133 - ini_file reports ok when it only adds a missing final newline

- Issue: https://github.com/weirdbricks/krikri/issues/3133
- Class: tier-1 behaviour - community.general's `do_ini` appends a missing
  trailing newline and sets `changed = True` before option handling, even
  for an absent no-op or check mode. krikri's split/join dropped the
  distinction, reported ok and never wrote the newline.

**Fix.** `plugins/ini_file.cr` tracks the missing final newline when
reading and sets `changed` like real (and writes the newline-only change,
except in check mode). It also reads with Python's text-mode rules
(UTF-8 BOM discard, universal newlines) so the same read path matches.

**Fixture.** The issue's `[sec]\nopt = 1` (no newline) repro task (dest
scratch-adapted) plus an absent no-op that has the same newline-only
change. `env.txt`/`envcoll` pin community.general 12.5.0. `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
