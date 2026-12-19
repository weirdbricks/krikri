# 3086 - community.general.xml XPath error shapes

- Issue: https://github.com/weirdbricks/krikri/issues/3086
- Class: tier 2 structured output (XPath error message and embedded tree context)

## What diverged

Three XPath failure shapes in `community.general.xml`:

- `/web-app/[` must fail at compile time with `Syntax error in xpath expression: /web-app/[ (Invalid expression)` (real's `validate_xpath` calls `etree.XPath(xpath)` before parsing the XML source), not reach target auto-creation.
- An undefined namespace prefix must surface lxml's evaluation error: `Xpath ... causes a failure: Undefined namespace prefix` followed by the serialized tree as Python bytes repr (`  -- tree is b'...'`), not be swallowed as an empty match.
- A non-simple XPath (`//zzz`) that falls into `check_or_make_target` must include the ` tree is b'...'` suffix.

## Fixture

`x.xml` and `ns.xml` are the issue's input documents; the playbook runs the issue's three task shapes with paths adapted to the scratch copy. `expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6 + community.general 12.5.0.
