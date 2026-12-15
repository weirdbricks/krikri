# #2908 - a task argument literal tagged `!unsafe` is still templated

- Issue: https://github.com/weirdbricks/krikri/issues/2908
- Class: behaviour (tier 1: a value the author marked `!unsafe` reaches the
  module rendered)

**What diverged.** `debug: msg: !unsafe "{{ quote_var }}"` printed
`say "hi"` (the rendered value) where real prints `{{ quote_var }}` verbatim.
ansible-core tags the scalar AnsibleUnsafeText at YAML construction, so every
templating path returns it untouched; krikri's registry recorded the tagged
text (the playbook pre-scan) but no substitution seam consulted it for the
text being templated - only for variable values - so the argument was rendered
like ordinary template text. The same loss applied to a leaf inside a
mapping/list argument.

**Why.** Substitution, whole-span native typing and the per-leaf container
renderers all consult the registry now, so a value written with `!unsafe` on
a task argument is returned verbatim exactly like one that arrives through a
variable.
