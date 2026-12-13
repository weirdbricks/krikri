# #2784 - verbosity-skipped debug result lacks skipped_reason

- Issue: https://github.com/weirdbricks/krikri/issues/2784

**What diverged.** Real's below-threshold debug branch records
`{"changed": false, "failed": false, "skipped": true, "skipped_reason":
"Verbosity threshold not met."}` and its callback shows that reason in the
`-v` skip line (the standard skip keys are filtered out first, but
`skipped_reason` is not). krikri omitted the key in both places.

**Fixture.** Run with `-v` (flags.txt): a `verbosity: 2` task skips and is
registered, a second one skips unregistered, and the registered result is
dumped. `expected.out` is real ansible-core 2.21.6.
