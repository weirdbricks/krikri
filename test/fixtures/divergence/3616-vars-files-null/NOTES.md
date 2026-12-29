# #3616 - null vars_files item rejected as NoneType

- Issue: https://github.com/weirdbricks/krikri/issues/3616


A top-level null vars_files is empty (real get_vars_files returns []), but a `null` ITEM
in the list is templated to None and rejected as type NoneType with the help text on the
same line (no Origin excerpt for an untagged None).
