# 3618 - free-form raw params on non-raw actions

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: executor / Task._post_validate_args raw params refusal

## What diverged

`debug: hello` (any non-raw action with free-form `_raw_params`) was passed to
the action's argument spec and reported "Unsupported parameters ...: _raw_params"
instead of real's Task._post_validate_args refusal:
"Task failed: Action 'ansible.builtin.debug' does not support raw params."
with the two-segment [ERROR] chain (task Origin, caused-by Origin at the module
key) and rc=2. krikri now implements the general refusal for actions outside
RAW_PARAM_MODULES / supports_raw_params, preserving the raw-command family and
other supported actions.
