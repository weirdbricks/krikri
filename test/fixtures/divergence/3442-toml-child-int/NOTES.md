# #3442 - non-string TOML child group name

- Issue: https://github.com/weirdbricks/krikri/issues/3442
- Real ansible-core 2.21.6 (`plugins/inventory/toml.py`) refuses
  `children = [42]` with "Invalid group name supplied, expected a
  string but got <class 'int'> for 42". Krikri stringified it.
