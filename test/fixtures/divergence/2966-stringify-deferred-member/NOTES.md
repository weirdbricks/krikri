# #2966 - filters that stringify a container fail on its undefined member

- Issue: https://github.com/weirdbricks/krikri/issues/2966
- Modules: `ansible.builtin.debug`
- Class: behaviour

**What diverged.** `string`, `to_yaml`, `to_nice_json` and other filters that
turn a whole container into text printed an undefined member's raw template, so
conditionals on the result ran.

**Limit.** `u ~ ''` (an operator, not a filter) and `map('string')` still
print the raw member.
