# 2252 - timorunge.freeipa_client: extra fact deprecation from a list item real never renders

- Issue: https://github.com/weirdbricks/krikri/issues/2252
- Role: `timorunge.freeipa_client` (ubuntu), round `round29937494`
- Evidence: `logs___1796247513/timorunge_freeipa_client/compare_cold.diff`

## What diverged

The role's `defaults/main.yml` builds its installer options as a list of
templated strings, the first of which names a variable the role expects the
caller to configure:

```yaml
freeipa_client_install_options:
  - "--domain={{ freeipa_client_domain }}"
  ...
  - "--hostname={{ freeipa_client_fqdn | default(ansible_fqdn) }}"
```

The round configures none of them, so the role's
`freeipa-client-install.yml` task fails while finalizing its command args:
the list is rendered in order and the FIRST item bottoms out at the
undefined `freeipa_client_domain`, which is the failure real reports.

Real templates the list lazily and IN ORDER, so that first item ends the
render - the last item's `ansible_fqdn` read never happens, and the
transcript carries no INJECT_FACTS_AS_VARS block at all. krikri rendered
the whole list anyway on two paths (the task-`vars:` pre-render and the
filter-chain head's recursive re-templating), so it printed one extra
block, Origin'd at `defaults/main.yml:20:5` - the 494 extra bytes of the
PLAY RECAP diff, in both phases.

## Case

`playbook.yml` runs the role's own `defaults/main.yml` and
`tasks/freeipa-client-install.yml` through a `tasks/main.yml` that only
includes it: the role's other tasks install the FreeIPA client packages
with apt and resolve a distro vars file, which a case host has neither the
packages nor the config for. The task itself never runs a command - its
args fail to finalize on the same undefined `freeipa_client_domain`, so
the transcript is exactly the round's failing-task output.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6: the failure chain and no deprecation block.
