# #3616 - invalid variable name for bool YAML key

- Issue: https://github.com/weirdbricks/krikri/issues/3616


A bare `true:` key is a Python bool key: validate_variable_name names it 'True' of type
'bool', and the untagged bool loses its Origin so real prints Origin: <unknown> and the
repr True.
