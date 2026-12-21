# #3138 - community.general.dnf_config_manager full byte-to-byte comparison

- Issue: https://github.com/weirdbricks/krikri/issues/3138
- Class: behavioural parity audit against ansible-core 2.21.6 +
  community.general 12.5.0.

The case pins community.general 12.5.0's `dnf_config_manager.py` through
its own `envcoll/` tree and covers the argument-validation shapes that run
before the module's hard-coded `/usr/bin/dnf` check, including null/dict
names, quoted JSON-looking strings (literal and templated), native
empty-list vs quoted `[]`, list members containing commas, bool/int names,
and choice errors for bool/null/list state. The dnf interaction shapes
(enable/disable, check mode, parse errors, run_command failures, post-check
failure and the vanished-repo KeyError) need a fake `/usr/bin/dnf`, so they
are pinned by `test/unit/dnf_config_manager_parity_test.cr` and recorded
in `test/fixtures/divergence/live/cases.txt`.
