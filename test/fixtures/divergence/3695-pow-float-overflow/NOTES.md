# #3695 - pow returns Infinity on float overflow

- Issue: https://github.com/weirdbricks/krikri/issues/3695
- Filter: `pow` (`FilterCore.pow`)

CPython's `math.pow(10, 1000)` raises `OverflowError: math range error`,
which ansible surfaces as the filter failure, while Crystal's `Float64#**`
returns `Infinity`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
