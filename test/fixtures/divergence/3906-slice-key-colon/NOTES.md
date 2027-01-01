# Issue #3906

- Issue: https://github.com/weirdbricks/krikri/issues/3906
- Diverged: slicing a value reached through a quoted dict key containing a
  colon (`xq['a:b'][ns:]`, `xq['a:b'][::0]`) failed with `'xq' is undefined`,
  where real ansible-core 2.21.6 treats the quoted colon as key text and
  reports the real slice-bound TypeError / zero-step ValueError.
- Why: `array_slicer.cr` tested `includes?(':')` and split `':'` blindly in
  the fallback path, so `resolve_path` rejected `'a:b'` as a slice spec and
  `slice()` returned `"undefined"` before validating the actual slice.
- Fix: the colon checks in `slice()`, `resolve_path()` and
  `parse_slice_spec()` now scan with `QuoteScanState`, so only unquoted
  colons act as slice punctuation.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
