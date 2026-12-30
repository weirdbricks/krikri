# #3699 - omit is a plain string sentinel instead of an Omit object

- Issue: https://github.com/weirdbricks/krikri/issues/3699

**What diverged.** `omit` resolved to krikri's internal sentinel string, so
`'a' ~ omit` rendered ``a`` (the sentinel was stripped at output) instead of
real ansible's ``a<<Omit>>``, and `'a' + omit` rendered ``a`` instead of
failing with `can only concatenate str (not "_OmitType") to str`.

**Fix.** Model `omit` as a host object mirroring ansible's `_OmitType`
singleton (`str`/`repr` `<<Omit>>`, truthy, no arithmetic), converting back to
the internal sentinel only when crossing the JSON boundary.
