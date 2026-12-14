# #2802 - unknown inventory plugin is worded by real's `auto` plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2802
- Class: output diagnostics (inventory source failure wording)

**What diverged.** A YAML inventory source whose top-level `plugin:` key
(here `plugin: nosuchplugin`) names no installed plugin is refused by
real's `auto` inventory plugin with its own text:

```
[WARNING]: Failed to parse inventory with 'auto' plugin: inventory config '<WORK>/inv.yml' specifies unknown plugin 'nosuchplugin'
```

krikri put its own message in the same block instead:
`Inventory plugin 'nosuchplugin' is not supported (supported: host_list,
ini, yaml, toml, constructed, aws_ec2)`, a krikri-only sentence naming an
internal allow-list. The rest of the source-failure shape (the `yaml` and
`ini` attempts below it, their `Origin:` lines, and the closing
`Unable to parse ... as an inventory source` warning) already matched.

**Root cause.** `InventoryPlugins.parse_plugin`'s custom-plugin fallback
caught `PythonInventoryRunner::Unavailable` (no `inventory_plugins/
<name>.py` declares the name) and re-raised its own "not supported" text.
That swallowed the rejection before `parse_auto_source`'s own
`Unavailable` rescue - which already carries real's wording and the raw
plugin token as written - could run.

**Fix.** The fallback lets `Unavailable` propagate, so `auto` reports the
rejection exactly as real's `inventory_loader.get` returning no plugin
does.

**This case.** The issue's `inv.yml` (`plugin: nosuchplugin` plus an `all:`
group) is passed with `-i inv.yml` on top of the harness's implicit
`-i localhost,`; the play's `groups` dump pins that the failed source
contributed no host. Captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `env.txt` silences this capture machine's own
cryptography deprecation warning, which krikri cannot emit (see the corpus
README).
