# #2721 - inventory source dispatch ignores enable_plugins and plugin markers

- Issue: https://github.com/weirdbricks/krikri/issues/2721
- Class: inventory source dispatch (`[inventory] enable_plugins`)

**What diverged.** krikri parsed each `-i` source by looking at the path
(extension, executable bit, comma) through a hardcoded format list, so the
plugin configuration real runs through never applied:

- With `[inventory] enable_plugins = host_list, script, yaml, auto` (no
  `ini`), real has no plugin that claims an INI file: it warns
  `Unable to parse ... as an inventory source` and runs on the implicit
  localhost only. krikri still parsed the file and ran on its hosts.
- A YAML document with a truthy top-level `plugin:` key is plugin
  CONFIGURATION, not an inventory: real's yaml plugin refuses it
  (`Plugin configuration YAML file, not YAML inventory`), and `auto` then
  either re-raises the same for `plugin: yaml` or refuses `plugin:
  host_list` because that plugin's `verify_file` needs a non-existent path
  with a comma. krikri read `plugin: yaml` as an ordinary YAML inventory
  and treated `plugin: host_list` as a file source.

**Root cause.** `InventoryParser.parse_source` dispatched on the path shape
without consulting `INVENTORY_ENABLED` (never read from `ansible.cfg` or
`ANSIBLE_INVENTORY_ENABLED`), and `parse_yaml` deliberately exempted the
`yaml` plugin marker instead of rejecting every plugin-config document.

**Fix.** Dispatch now mirrors `inventory/manager.py`: the enabled plugins are
tried in their configured order, each one's `verify_file` (readable file,
then the plugin's own extension/executable/comma rule) decides whether it is
attempted, and the first that parses wins. `auto` reads the document's
`plugin` key, re-runs that plugin's `verify_file` and dispatches to it. The
yaml plugin now refuses a truthy `plugin:` key.

**This case.** `ansible.cfg` is the issue's `enable_plugins` restriction;
the harness's `-i inventory.ini` is the INI trigger source and `flags.txt`
adds the issue's `inv.yml` (`plugin: yaml` + a real group tree) with a
second `-i`. Both sources are rejected, so `expected.out` pins the
source-level warning (no exception text) for the disabled-`ini` source and
the yaml+auto failure blocks real prints for the plugin-config document.
Captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`;
`env.txt` silences this capture machine's own cryptography deprecation
warning, which krikri cannot emit (see the corpus README).
