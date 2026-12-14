# #2755 - the config lookup answers an option no config definition covers

- Issue: https://github.com/weirdbricks/krikri/issues/2755

**What diverged.** Real's config lookup resolves a term through the config
manager, which raises `AnsibleUndefinedConfigEntry` for any name no config
definition covers; the plugin's wrapper reports it as `The lookup plugin
'config' failed: No config definition exists for '<name>'.` and the task
fails. krikri answered `""` for such a name, a value indistinguishable from a
defined empty setting. `remote_tmp` is the same case without plugin kwargs: it
only exists as a connection/shell plugin option, not a global one.

**Fixture.** Three debug tasks over an implicit localhost: a typo'd global
option, the plugin-scoped option without `plugin_type`/`plugin_name`, and a
multi-term `wantlist=True` call whose SECOND term is unknown (real validates
every term before returning anything). `expected.out` is real ansible-core
2.21.6, captured with `PYTHONWARNINGS=ignore` (this box's ansible import
chain prints a CryptographyDeprecationWarning on stderr, unrelated to the
case).
