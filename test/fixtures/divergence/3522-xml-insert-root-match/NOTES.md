# 3522 - community.general.xml: insertafter/insertbefore on a root match

- Issue: https://github.com/weirdbricks/krikri/issues/3522
- Class: real failure - krikri used to report `ok` and change nothing

## What the issue raised

With `add_children` plus `insertafter: true` or `insertbefore: true`, an
`xpath` that matches the document's root element makes real ansible fail
the task. krikri returned `ok` silently, because `insert_target_children`
returned when the match had no parent element.

## What real does

Real `insert_target_children` (community.general xml.py):

- `insert_target[loc_index].getparent().index(insert_target[loc_index])`
  runs first. `loc` is the first match for insertbefore and the last match
  for insertafter. When the loc match is the document root, `getparent()`
  is None and the call raises `'NoneType' object has no attribute 'index'`.
- `parent = insert_target[0].getparent()` runs next and does not raise.
- `parent.insert(...)` runs once per child. When the first match is the
  root but the loc match is a nested element, `parent` is None and the
  call raises `'NoneType' object has no attribute 'insert'`.

Either exception escapes `main()`, so the task fails as a module crash
(`Task failed: Module failed: ...`) before `finish()` writes anything. No
file write and no backup. Check mode fails the same way, because the insert
runs on the in-memory tree.

Probed against ansible-core 2.21.6 + community.general 12.5.0 (the CI pin):

- `/root` over `<root><a/></root>`, insertafter and insertbefore: `'index'`.
- the same for a `path:` file with `backup: true`: `'index'`, file and backup
  untouched.
- check mode: `'index'`.
- `//a` over `<a><b/><a/></a>`, insertafter (last match nested): `'insert'`.
- `//a` over the same document, insertbefore (first match is the root):
  `'index'`.
- an xpath that matches nothing: `ok`, no change.
- `add_children: []` on the root: `ok`, no change.

## What krikri does

`plugins/xml.cr`'s `insert_target_children` now reports the same two crash
messages through `crash_result`, in the same order as real: the `index`
lookup on the loc match first, then the `insert` on the first match's
parent, which only fails when there is at least one child to insert. No
write happens on either path.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6 with `ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections`
(community.general 12.5.0). `target.xml` is the input file for the file-mode
task; the capture runs in a scratch copy, so the case directory is never
changed.
