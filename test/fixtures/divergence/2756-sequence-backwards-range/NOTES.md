# #2756 - the sequence lookup returns [] for a backwards range without a negative stride

- Issue: https://github.com/weirdbricks/krikri/issues/2756

**What diverged.** sequence.py's `sanity_check()` refuses a positive stride with
`end < start` (`to count backwards make stride negative`) and a negative stride
with `end > start` (`to count forward don't make stride negative`), and the
lookup fails the task with that message. krikri skipped the check and returned
an empty list, so a caller saw a valid empty range where real stops the play.
`with_sequence:`'s LoopResolver is a separate implementation and keeps its own
behavior; this case covers the lookup only.

**Fixture.** Four debug tasks over an implicit localhost: `start=1 end=0`, the
shorthand `3-1`, a forward range with `stride=-1`, then a valid descending
range (`start=3 end=1 stride=-1`) to prove the working form still works.
`expected.out` is real ansible-core 2.21.6, captured with
`PYTHONWARNINGS=ignore` (this box's ansible import chain prints an unrelated
CryptographyDeprecationWarning on stderr).
