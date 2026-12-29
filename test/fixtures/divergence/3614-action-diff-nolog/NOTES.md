# #3614 - no_log: true leaked raw diff before/after in the registered result

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: no_log leak / diff rendering

**What diverged.** With `--diff` and `no_log: true`, real's
`ActionBase._get_diff_data` replaces `before` with `""` and `after` with
`" [[ Diff output has been hidden because 'no_log: true' was specified for this result ]]\n"`
(retaining both headers). krikri's `action_plugin_diff_entry` returned the raw
before/after content, visible through `register:` and `d1.diff`.

**Fixture.** Minimal localhost copy with shipped input files; the debug task
prints only the registered `diff` value (the scratch directory is normalized
to `<WORK>`). The inventory pins the interpreter for the copy module run.
