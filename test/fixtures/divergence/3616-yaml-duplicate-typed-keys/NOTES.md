# #3616 - duplicate mapping key warnings compare Python-semantic keys and merge overrides

- Issue: https://github.com/weirdbricks/krikri/issues/3616


PyYAML compares parsed keys: True == 1 == 1.0, False == 0 == 0.0, None only None; warning
messages use the duplicate key's Python repr and bool/None keys lose their Origin(real prints Origin: <unknown> + repr for bool, and a single line for None). A `<<`
merge key also makes an explicit key overriding a merged key a duplicate.
