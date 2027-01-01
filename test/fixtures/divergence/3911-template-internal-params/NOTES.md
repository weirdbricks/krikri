# 3911 - template with copy internal parameter is not rejected

- Issue: https://github.com/weirdbricks/krikri/issues/3911
- Class: template action plugin delegated copy internal-parameter rejection

## What diverged

`ansible.builtin.template` renders `src` and delegates to the copy action
plugin with the original args still attached. Real's copy action `_run`
rejects `_original_basename`/`_diff_peek` with a raised AnsibleActionFail
before its required/mutual-exclusion checks; krikri accepted the internal
parameter and deployed the file.
