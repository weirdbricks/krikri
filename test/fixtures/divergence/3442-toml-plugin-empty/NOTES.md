# #3442 - falsy TOML `plugin:` key

- Issue: https://github.com/weirdbricks/krikri/issues/3442
- Real ansible-core 2.21.6 (`plugins/inventory/toml.py`) tests
  `data.get('plugin')` for truthiness, so `plugin = ""` is an ordinary
  (skipped) group named `plugin`, not a plugin configuration file.
  Krikri refused it on the key's presence alone.
