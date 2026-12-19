# 3109 - community.general.xml: set/add children move semantics and tails

- Issue: https://github.com/weirdbricks/krikri/issues/3109
- Class: tier 1 behavioural (resulting document bytes differ)

## What diverged

Real builds the new children ONCE per task and reuses the same element
objects for every xpath match: `node.extend(new_kids)` MOVES an
already-parented element (lxml semantics), so with several matches the
children end up under the LAST match and the earlier ones lose them - and
`replace_children_of`'s `match.remove(element)` deletes each old child's
tail text WITH it. The idempotency probe compares `etree.tostring(child)`
WITH its tail (with_tail defaults true), so a tailed pretty-printed child
always triggers the replacement. krikri left the tails behind (its tail is a
separate text sibling) and produced a different document.

## Why

`plugins/xml.cr`'s set_target_children now mirrors
set_target_children_inner/replace_children_of step for step: tail-aware
equality, `remove_with_tail` (element + its following text), and the shared
kid objects appended per match (KXML's append_child moves a parented node,
matching xmlAddChild); insertbefore/insertafter go through lxml's
element-index insert() position instead of raw sibling adjacency.

## Fixture

`x.xml` is the case's own scratch document. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6 +
community.general 12.5.0 (captured with
`ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections` so the scratch HOME
resolves the pinned collection instead of the system 11.2.1). The case
runs with `--diff` (flags.txt) so the pretty renders real diffs -
`etree.tostring(orig_doc/tree, pretty_print=True)` behind bare
`--- before`/`+++ after` labels - are pinned alongside the tree mutation,
and the closing slurp pins the exact file bytes (a pretty_print: true
write ends in a newline, which `lookup('file')` would strip).
