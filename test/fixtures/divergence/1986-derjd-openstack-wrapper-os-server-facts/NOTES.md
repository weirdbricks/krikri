# #1986 - derjd.openstack_wrapper's bare `os_server_facts:` is refused at load

- Issue: https://github.com/weirdbricks/krikri/issues/1986
- Role: `derjd.openstack_wrapper` (rocky host, round `logs___1795896306`, round29931656)
- Class: behavioural bug - exit code and block count differ (ansible rc=4
  with one output block, krikri rc=2 with a full PLAY RECAP)

**What diverged.** The role's `tasks/inventories.yaml:3` names the legacy bare
`os_server_facts`. ansible-core 2.21's builtin runtime still redirects that
spelling onto `openstack.cloud.os_server_info`, and the captured
openstack.cloud release (2.4.1) ships no such module - its 94 module files
carry none of the `os_*_info` names and its `meta/runtime.yml` has no
plugin_routing alias for them. Real's loader therefore follows the redirect,
finds nothing and refuses the whole playbook at LOAD time: rc=4, no PLAY
output, only the `[ERROR]: couldn't resolve module/action 'os_server_facts'.`
line plus the task's Origin block (281 bytes cold and warm). The refusal lands
on `inventories.yaml` rather than `keys.yaml` because every other legacy
spelling in the role (`os_keypair`, `os_image`, `os_network`, `os_server`, ...)
resolves onto a real 2.x module file - 53 of the 63 builtin redirects into
openstack.cloud do.

krikri treated the redirect target as undecidable and ran the play: the
`Uploading ssh keys` task failed to finalize `os_keys` (undefined, exactly as
real would once it could load the role) and the run ended with a PLAY RECAP
and rc=2 - five blocks where real printed one.

**Fixture.** The role is copied verbatim from the Galaxy install (1.3.4); only
the play is adapted to localhost. `expected.out` was captured from real
ansible-core 2.21.6 by `bin/krikri-capture-case`.

**Fix.** The captured openstack.cloud release was probed for the ten legacy
redirect targets it does not ship
(`CollectionIndex::CAPTURED_RELEASE_ABSENT_MODULES`): a collection krikri runs
none of the modules of keeps no plugin file tree in the capture, so the
redirect chain could only answer "undecidable" for its leaves. With those ten
recorded, the existing bare-redirect carve-out (issue #1763) refuses the
playbook at load with real's own `[ERROR]` line and Origin block, while the
other 53 legacy spellings and every openstack.cloud FQCN spelling keep the
graceful unavailable-module flow.

Replayed in-process by
`test/integration/divergence_cases/1986-derjd-openstack-wrapper-os-server-facts.cr`.
