# #3787 - subelements stringifies list-form field items

- Issue: https://github.com/weirdbricks/krikri/issues/3787
- Task: `[{1:[9]}] | subelements([1])` in a debug msg
- Class: tier 1 behaviour (typed dict-key lookup in a filter)

**What diverged.** Real ansible-core 2.21.6 keeps list-form `subelements`
field items as their original Python types, so the int key `1` finds the
YAML dict's int key `1` (and bool `True` equals int `1`). krikri coerced every
field item to a string, missing the marked int key and printing `'1'` instead
of `1` in the missing-key error.
