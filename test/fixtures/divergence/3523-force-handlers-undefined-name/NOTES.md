# #3523 - --force-handlers still runs a listen-notified handler whose name fails

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

The failed host still flushes its handlers under --force-handlers, so the handler runs and the recap is failed=1 rc=2. Krikri skipped the handler.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
