# 3109 - community.general.xml: set_children/add_children never decoded

- Issue: https://github.com/weirdbricks/krikri/issues/3109
- Class: tier 1 behavioural (every children task failed; several error
  shapes were invented)

## What diverged

`set_children:`/`add_children:` are `type='list', elements='raw'`, and
Ansible's check_type_list hands the module a REAL list whose members keep
their YAML types: a string arg comma-splits ("c1,c2" -> two children) while a
list member containing a comma stays ONE child (["a,b"] -> lxml "Invalid tag
name 'a,b'"), an int/NoneType member fails "Invalid child type: <class 'X'>.
Children must be either strings or hashes.", a one-key dict builds a nested
element (`_` children, `+value` text, the rest attributes) and its bad shapes
take lxml's own failures ("Can only create children from hashes with one
key", "list index out of range", "Argument must be bytes or unicode, got
'X'", "Invalid children type: <class 'str'>, must be list."), and
input_type: xml parses each child as a fragment ("Error while parsing child
element: ..."). krikri's wire comma-joined scalar lists and its decode only
accepted JSON text, so EVERY children task failed "Invalid set_children
type: must be a list" where real changed the document.

## Why

Two layers. The parser's generic list wire comma-joins scalar members - the
same text a string arg arrives as - so `playbook_parser.cr` now ships these
two params' native containers under the whole-value literal marker (the
`fail: msg:` wire). `plugins/xml.cr` decodes them with check_type_list's own
rules and materializes children exactly like community.general's
child_to_element, including the tag/attribute name validation and the
uncaught-exception ("module crash") wording for the shapes lxml raises on.

## Fixture

`x.xml` is the case's own scratch document. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6 +
community.general 12.5.0.
