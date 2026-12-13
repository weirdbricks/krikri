# #2661 - sixteen native modules had no argspec entry, so a typo'd option reached the plugin unvalidated

- Issue: https://github.com/weirdbricks/krikri/issues/2661
- Class: behaviour / structured output - a task real ansible fails at
  argument-spec validation krikri ran (the plugin's own narrower check, or
  accepted the option outright)

**What was missing.** `data/argspecs.json` carried no entry for
ansible.builtin.deploy_helper, ansible.builtin.homebrew_cask,
community.docker.docker_volume, community.general.dconf,
community.general.deploy_helper, community.general.dnf_config_manager,
community.general.flatpak, community.general.flatpak_remote,
community.general.homebrew, community.general.homebrew_cask,
community.general.osx_defaults, community.general.redis,
community.general.zfs, community.general.zypper and
containers.podman.podman_container (15 on current main; the issue's 16th,
community.rabbitmq.rabbitmq_plugin, already has one). Without an entry the
controller-side ArgspecValidator never ran, so validation was whatever each
plugin hand-ported - several plugins (dconf, homebrew, homebrew_cask,
deploy_helper) had no unsupported-parameter check at all.

**Fix.** The 15 entries are restored, captured by
`scripts/gen_argspecs.py --skip-probe` from the pinned snapshot
(community.general 12.5.0, community.docker 5.2.1, containers.podman
1.17.0 - the versions data/argspecs.json is captured from, see
KNOWN_MISSING.md), merged into the table without touching any existing
entry. community.docker.docker_volume is marked `no_validate` (the
NO_VALIDATE_WITH_SPEC pattern dnf already uses): its plugin runs the full
check chain over native YAML values (#2638 corpus case), which the generic
validator, seeing demoted text, answered worse (`labels: 5` as
"is of type str") - the spec entry still serves lint and documents the
module's own declaration.

**Fixture.** One task per module (all 16 from the issue), each carrying
only the module's required arguments beside `bogus_param_xyz: 1`, so the
unsupported-parameters check - last in AnsibleModule's order - is the one
that fires. Every task fails before the module body runs. `env.txt` pins
the collections to the shipped pinned trees (12.5.0 / 5.2.1 / 1.17.0 /
rabbitmq 1.6.0): this host's bundled ansible collections (general 13.5.1,
podman 1.21.2) declare extra options the pinned snapshot can never print.
Same pattern as 2641 and 2414.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
