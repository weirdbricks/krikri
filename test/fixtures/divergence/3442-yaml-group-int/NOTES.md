# #3442 - non-string YAML top-level group key

- Issue: https://github.com/weirdbricks/krikri/issues/3442
- Real ansible-core 2.21.6 (`plugins/inventory/yaml.py`, `_parse_group`
  via `InventoryData.add_group`) refuses an unquoted `42:` group with
  "Unable to add group 42: Invalid group name supplied…". Krikri
  stringified it and declared a group named `42`.
