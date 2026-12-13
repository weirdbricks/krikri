# #2733 - a `.json` inventory source is a YAML inventory, not INI

- Issue: https://github.com/weirdbricks/krikri/issues/2733
- Class: inventory parse (extension dispatch / inventory plugin selection)

**What diverged.** Real's `yaml` inventory plugin claims `.json` by default
(`yaml_extensions` = ['.yaml', '.yml', '.json']; JSON is a YAML subset), so a
JSON source gets the groups/hosts/vars/children shape. krikri routed every
extension except `.yml`/`.yaml` to the INI parser, so the first JSON line
became a host named `{"all":` and the `web` group never existed.

**Fixture.** The issue's repro, extended with the nested `sub` group and group
vars that real supports: `inventory.json` is supplied as a second `-i` source
through `flags.txt` (the corpus harness always names its own inventory
`inventory.ini`, and the first, default `-i localhost,` keeps the play target
stable). `expected.out` was captured from real ansible-core 2.21.6 and lists
the `web`/`sub` members plus `w1`'s host var and inherited group var.

**Not covered here.** `enable_plugins` selection (issue #2721) and the
multi-plugin warning/fallback text for an unparseable JSON source remain
outside this fix; the extension mapping is what routes `.json` to the YAML
plugin in the default plugin order.
