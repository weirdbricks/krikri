# #3523 - two handlers with the same failing name on one topic run once

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

Real dedupes listen: matches by the handler's name, which for a failing template is the raw text, so the second identical copy does not run. Krikri ran none.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
