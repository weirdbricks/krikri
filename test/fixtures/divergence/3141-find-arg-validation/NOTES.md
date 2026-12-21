# 3141 - ansible.builtin.find argument validation shapes

- Issue: https://github.com/weirdbricks/krikri/issues/3141
- Class: find argspec/body validation against ansible-core 2.21.6

Pins find's `mode: raw` non-string guard (an unquoted YAML `0644` is int
420 in real ansible and fails "value is of type int"; `[644]` is list;
`true` is bool; falsy `0`/`false` mean no mode) plus the choice/int/age/size
failure result shapes and key order. `expected.out` is
`bin/krikri-capture-case` on ansible-core 2.21.6.
