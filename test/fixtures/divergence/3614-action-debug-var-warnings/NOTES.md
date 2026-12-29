# #3614 - debug: var: results omitted the real `warnings` arrays

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: result shape (action-plugin warnings) / loop aggregate

**What diverged.** Real's debug action result carries `warnings` entries for
replaced undefined markers (`"Encountered N template error(s).\nerror ..."`)
and for the Omit placeholder (`"The result of the `var` expression could not
be omitted; a placeholder was used instead."`), including each loop-item result
and the loop aggregate. krikri printed the console warning but omitted the
`warnings` key from every registered result.

**Fixture.** Minimal localhost debug var tasks covering a bare undefined, the
omit singleton, a multi-marker expression, a lazy map with distinct Origins,
and a looped item. Results are shown via `to_json` to pin the registered shape.
