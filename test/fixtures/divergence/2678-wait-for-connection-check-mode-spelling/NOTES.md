# #2678 - wait_for_connection check-mode skip spelling

- Issue: https://github.com/weirdbricks/krikri/issues/2678
- Class: krikri `wait_for_connection` action plugin, check mode

**Verified against real ansible-playbook 2.21.6** (capture tool above):
under `--check` and under per-task `check_mode: true`, for BOTH the bare
`wait_for_connection:` and the `ansible.builtin.wait_for_connection:`
spellings, real returns the bare `{changed, failed, skipped}` shape with
NO `msg` key at all — its action plugin does `return dict(skipped=True)`
in `ansible/plugins/action/wait_for_connection.py`, and the executor
backfills `changed`/`failed`. No
`remote module (...) does not support check mode` text exists on this
path in real, for either spelling.

**krikri already matched end-to-end before this fix**, for the same
reason: the executor's action-level gate
(`argspec_validation_result`, `action_level_only` + convertible ints +
check mode) synthesizes that bare `{skipped, failed, changed}` result
and the plugin binary is never dispatched in check mode through a
playbook. `plugins/wait_for_connection.cr`'s own check-mode branch
carried only `msg: ""` + `omit_changed`/`skipped`, so its wire was
`{"skipped":true}` — also msg-less once normalized.

So the issue's premise (a `_module_name`-built
`remote module (<FQCN>) does not support check mode` message in this
plugin) describes code that is not in this file at this commit — the
analogous `_module_name`-built messages live in e.g. `tempfile.cr`,
`expect.cr`, `cronvar.cr`, whose modules really do emit that text.
Changing this plugin's dead-in-playbook branch to build such a message
from `_ansible_action_name` would INTRODUCE a divergence (a `msg` key
real never sends). The fix instead pins the verified shape with this
corpus case and a direct-plugin regression in
`wait_for_connection_test.cr` asserting the bare and FQCN spellings
both yield the msg-less skip, and documents the finding here so the
next reader does not "apply the wait_for one-liner" blindly.

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6, never from krikri.
