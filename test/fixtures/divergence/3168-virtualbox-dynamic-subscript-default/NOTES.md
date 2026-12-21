# #3168 - dynamic subscript key under a default filter lost its whole-value read

- Issue: https://github.com/weirdbricks/krikri/issues/3168
- Role: robertdebock.virtualbox (round round29964655)
- Class: the package name argument rendered as raw template text
  `virtualbox-{{ virtualbox_version }}`, so the package module failed to find
  the package and the task went fatal.

## What diverged

`virtualbox_package` is
`"{{ _virtualbox_package[ansible_facts['os_family']] | default(_virtualbox_package['default']) }}"`.
The dynamic subscript key records `_virtualbox_package` as a whole-value read,
but the `default` argument's static subscript path later overwrote that nil
entry in `ExpressionReadPaths#record`, narrowing preparation to only the
`default` member. The selected `Debian` member's own template was left raw.
The case keeps the role's expression verbatim and reads the package variable
with `debug`, an in-process adaptation of the role's package task.
