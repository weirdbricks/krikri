# #3523 - listen: list, two failing-name handlers on one topic, plus a good one

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

Both failing handlers run (each its own banner); a handler listening to the topic in a list runs too. Krikri ran none of them.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
