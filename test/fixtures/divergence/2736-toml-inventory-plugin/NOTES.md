# #2736 - the built-in toml inventory plugin was not implemented

- Issue: https://github.com/weirdbricks/krikri/issues/2736
- Class: inventory parse (extension dispatch / missing built-in plugin)

**What diverged.** ansible-core 2.21.6's default INVENTORY_ENABLED is
`[host_list, script, auto, yaml, ini, toml]`, and the `toml` plugin claims
every `.toml` source. krikri had no TOML parser, so a `.toml` file fell
through the extension dispatch to the INI parser: `[web.hosts]` became a
group literally named `web.hosts` and the host line `w1 = { ... }` was read
as a host variable assignment, leaving `web` without its host and `w1`
without its group.

**Fixture.** The issue's own `inventory.toml`, supplied as a second `-i`
through `flags.txt` (the harness always passes its default `-i localhost,`
first), plus a play on localhost that inspects `groups`/`hostvars` from the
outside. `expected.out` was captured from real ansible-core 2.21.6.

**Implementation.** `src/krikri/toml_parser.cr` is a self-contained TOML 1.0
reader producing the same `YAML::Any` tree the YAML inventory plugin parses,
and `InventoryParser.parse_toml` walks it with the toml plugin's own rules
(`hosts`/`vars` tables, `children` a list of group names). A datetime value
becomes Python's `isoformat()` text and an integer wider than Int64 becomes
the engine's bigint sentinel, matching what real prints for each.
