# #3523 - a listen:-notified handler with an undefined name runs, under the error marker

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

Real searches handlers by name first, skipping one whose name does not template, then by listen: topic alone. The handler still runs, banner `RUNNING HANDLER [restart << error 1 - 'undef_v' is undefined >>]`, preceded by the "Encountered 1 template error." block. Krikri skipped it silently and exited 0.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
