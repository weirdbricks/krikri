# 3493 - community.general.xml: insertafter across parents

- Issue: https://github.com/weirdbricks/krikri/issues/3493
- Class: pin only - krikri already matches real output; no code change

## What the issue raised

`insert_target_children` takes the insert index from the loc match's
parent (the last match for insertafter) but inserts into the FIRST match's
parent. With matches under different parents the index only means
something in the parent it was counted in.

## What real does

Real `insert_target_children` (community.general xml.py) makes the same
split: `index_in_parent` comes from `insert_target[loc].getparent()`, and
`parent = insert_target[0].getparent()`, so each child is inserted at that
element index in the first match's parent (an index past the end appends).
Probed against ansible-core 2.21.6 + community.general 12.5.0 (the CI pin);
the playbook here pins five shapes:

- `//b` over `<root><p1><b/></p1><p2><b/></p2></root>`, insertafter:
  `<p1><b/><new/></p1>` (the issue's shape; the child lands in p1, not p2).
- insertafter where p2's last match sits at element index 1, so the child
  lands at element index 2 of p1: `<p1><a/><a/><new/><a/><b/></p1>`.
- two children across parents keep their order: `<p1><b/><n1/><n2/></p1>`.
- a last match nested one level deeper (`<p2><c><b/></c></p2>`): still p1.
- insertbefore uses the first match, which shares the parent, so it is
  unaffected: `<p1><x/><new/><b/></p1>`.

## What krikri does

`plugins/xml.cr`'s `insert_target_children` mirrors the same split (index
from `loc_parent`, insert into `matches.first.parent_node`), and the
`insert_at_element_index` lxml-style position gives the same bytes for all
five shapes. No output difference, so this case pins the behaviour so a
future "per-parent" fix cannot land without a deliberate capture change.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6 with `ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections`
(community.general 12.5.0). Inputs are `xmlstring:` so the case needs no
scratch document.
