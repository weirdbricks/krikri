# #3995 - ArraySlicer none slice bounds/steps

- Issue: https://github.com/weirdbricks/krikri/issues/3995

**What diverged.** The engine-fallback slice path evaluated a `none`/`None`
bound or step (or a null variable) as a TypeError instead of mapping it to
Python's default bound/step. In the fallback context the TypeError raised
before the operand value was resolved, so real ansible's
`'nope' is undefined` was replaced by the slice-bound error message.

`expected.out` is real ansible-core 2.21.6.
