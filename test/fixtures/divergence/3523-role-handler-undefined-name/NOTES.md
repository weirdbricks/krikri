# #3523 - a role handler with an undefined name, notified through listen:

- Issue: https://github.com/weirdbricks/krikri/issues/3523
- Class: output gap (a handler whose name does not template was skipped even when a listen: topic notified it)

The role handler runs with the role-prefixed error-marker banner (`myrole : << error 1 - ... >>`). Krikri skipped it.

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
