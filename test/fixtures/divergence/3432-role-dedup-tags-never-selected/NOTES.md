# #3432 / #3433 - role entries that differ only in tags, run with --tags never

- Issue: https://github.com/weirdbricks/krikri/issues/3432
- Duplicate: https://github.com/weirdbricks/krikri/issues/3433
- Companion of `3432-role-dedup-tags`, run with `--tags never` (flags.txt)
- Class: the selected invocation was dropped (real runs one `shared` task per
  play; krikri ran none for the play's `roles:` list)

**What diverged.** With the dedup key missing tags, a play's `roles:` entry
`shared` tagged `alpha` and a later `shared` tagged `never` were one identity: the
`alpha` entry claimed it, and the `never` entry, the only one `--tags never`
selects, was dropped as a duplicate. Real ansible keeps both (their `tags:` lists
differ) and runs the `never` one. The meta dependency form of the same pair
(`alt_meta`) already matched, since a dependency duplicate is handled per host at
run time rather than dropped at load.

See `3432-role-dedup-tags/NOTES.md` for the identity rule.
