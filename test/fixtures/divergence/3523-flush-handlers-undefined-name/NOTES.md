# #3523 - meta: flush_handlers runs a listen-notified handler whose name fails

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

The handler runs at the flush, before the next task, with the error-marker banner. Krikri skipped it.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
