# Issue #3663

- Issue: https://github.com/weirdbricks/krikri/issues/3663
- Diverged: `sort(attribute='age,name')` in krikri resolved `age,name` as one
  literal key and missed instead of sorting by the comma-separated attribute
  list Jinja's `make_multi_attrgetter` builds.
- Fix: split the `attribute` value on commas, resolve each component (still
  supporting dotted paths), and compare the resulting list of values with
  case folding applied per component.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
