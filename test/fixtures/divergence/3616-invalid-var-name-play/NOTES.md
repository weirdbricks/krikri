# #3616 - invalid variable name in play vars (typed int key)

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Play vars keys go through validate_variable_name: `1:` refuses with the Python str name
and native type, Origin at the key.
