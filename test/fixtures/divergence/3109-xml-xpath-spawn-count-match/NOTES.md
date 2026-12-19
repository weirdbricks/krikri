# 3109 - community.general.xml: predicate spawn, count float, getpath paths

- Issue: https://github.com/weirdbricks/krikri/issues/3109
- Class: tier 1 behavioural + tier 2 structured output

## What diverged

Three shapes around xpath evaluation:

1. The `/child[pred]` auto-creation (check_or_make_target's RE_SPLITSUBLAST
   branch) spawns the child under each match and then materializes every
   predicate through a RECURSIVE check_or_make_target(nk, "./<pred>") - so
   `/web-app/servlet[@name='zzz']` with `value:` creates
   `<servlet name="zzz">1</servlet>`. krikri skipped that branch entirely
   and failed "Xpath ... does not reference a node!".
2. `count:` evaluates `count(/{xpath})` and reports the FLOAT result in msg
   ("found 2.0 nodes"); krikri printed an int.
3. `print_match:` renders lxml `tree.getpath()` paths through Python's
   json.dumps: same-named siblings carry `[N]` (1-based), a unique name gets
   no predicate, items join with `", "`, and a non-element match (attribute/
   text()) crashes with lxml's own "Argument 'element' has incorrect type
   (expected lxml.etree._Element, got lxml.etree._ElementUnicodeResult)".
   krikri's paths numbered all element siblings and its JSON was compact.

## Why

`plugins/xml.cr` gains the spawn branch (with the recursion on the spawned
element), evaluates `count(/...)` verbatim for the float, and reproduces
libxml2 xmlGetNodePath's numbering plus Python's json.dumps string form.

## Fixture

`x.xml` is the case's own scratch document. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6 +
community.general 12.5.0.
