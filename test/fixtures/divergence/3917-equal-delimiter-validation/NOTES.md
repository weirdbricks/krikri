# 3917 - template equal-delimiter validation skipped for plain content and wrapped as a syntax error

Issue: https://github.com/weirdbricks/krikri/issues/3917

Ansible merges the template task's delimiter overrides in Templar.from_kwargs
before it consults the template body or is_possibly_template, so equal
block/variable/comment start strings raise the bare ValueError
`Block, variable and comment start strings must be different.` even for a
plain-text source that would otherwise be handed back verbatim. krikri only
validated inside the render path, so plain content deployed instead of failing,
and rendered content reported the message wrapped as `Syntax error in template:
...`.

The delimiter values use `<%` because a literal `{{` task arg is itself
templated during task-arg finalization and fails earlier in real Ansible.
expected.out was captured with `bin/krikri-capture-case` from ansible-core
2.21.6.
