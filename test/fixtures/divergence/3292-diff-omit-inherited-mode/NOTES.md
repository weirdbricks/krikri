# #3292 - diff: "{{ omit }}" does not reset to inherited diff mode

- Issue: https://github.com/weirdbricks/krikri/issues/3292
- Class: behaviour - templated `diff:` resolving to omit ignored the inherited play/block diff value

**What diverged.** Ansible's `Base.post_validate_attribute` catches
`AnsibleValueOmittedError` and calls `set_to_context`, resetting the attribute
to its inherited parent value. That applies to both `check_mode:` and `diff:`,
and an inherited `diff: true` at play or block scope reaches a task unchanged.
Krikri reset `check_mode:` to its inherited value but fell back to the CLI
`--diff` flag for `diff:`, and had no play/block `diff:` inheritance at all,
so the copy diff block was missing.

**Fix.** Mirror the `check_mode:` resolution: carry play/block `diff:` values
(and templated expressions) into the task as the inherited fallback, and reset
an omitted `diff:` template to that inherited value or the CLI flag.

`expected.out` is captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case`.
