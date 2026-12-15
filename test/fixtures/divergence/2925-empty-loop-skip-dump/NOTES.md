# #2925 - empty loop skips omit changed and skip_reason from the -v dump

- Issue: https://github.com/weirdbricks/krikri/issues/2925
- Module: `ansible.builtin.command`
- Class: structured output (`-v` skip dump key set)

**What diverged.** A loop that resolves to zero items prints one `skipping:`
line in both engines, but from `-v` up real appends the cleaned skip result:
`changed: false`, `skip_reason` and `skipped_reason` for every module except
`debug`, whose dump real trims to `skipped_reason` alone. krikri printed only
`skipped_reason`, and the include-family zero-item sites printed no dump at
all.

**Why.** `ResultDisplay.skip_line_suffix_empty_loop` hardcoded the debug-shaped
single-key dump and took no module key; the empty-loop callers now pass the
module-keyed `changed` flag and the include sites route through the same
helper.

**Fixture.** The reporter's repro, adapted only to run against localhost;
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
