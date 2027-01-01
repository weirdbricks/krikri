- Issue: https://github.com/weirdbricks/krikri/issues/3882
- Diverged: `{{ [{}] | sum(start=true) }}` failed here with
  "unsupported operand type(s) for +: 'int' and '_AnsibleLazyTemplateDict'"
  where real ansible-core 2.21.6 names the left operand 'bool'.
- Why: CPython's `sum()` begins from the start value itself, so before the
  first successful addition the left operand's type is the start's own type
  (`bool` included). Once bool/int/bool is added the result is an int, and
  any float start or added float makes it a float.
- Fix: the krikri-jinja `sum` pre-scan tracks the left operand's type name
  from the start value and updates it on each numeric addition instead of
  reducing every non-float start to 'int'.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
