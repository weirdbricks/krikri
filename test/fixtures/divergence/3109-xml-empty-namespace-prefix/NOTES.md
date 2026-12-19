# 3109 - community.general.xml: empty-prefix namespace map must fail every xpath

- Issue: https://github.com/weirdbricks/krikri/issues/3109
- Class: tier 1 behavioural (tasks real fails ran - or failed differently)

## What diverged

A `namespaces:` mapping carrying an empty-prefix key (`"": uri`) makes lxml's
`tree.xpath(namespaces=...)` raise `TypeError: empty namespace prefix is not
supported in XPath` BEFORE any evaluation - on every call site, regardless of
the expression. Real therefore fails each task in this case's playbook with
that text in its own wrapper: set_target's "Xpath ... causes a failure" (with
the "document has namespace(s) ... no prefix(es) used in xpath!" note when the
root declares namespaces and the xpath is unprefixed), delete's "Couldn't
delete xpath target: X (...)", and the bare module-crash wording
("Task failed: Module failed: empty namespace prefix is not supported in
XPath") on the count/print_match/content/ensure paths. krikri evaluated the
unprefixed xpath against no namespace instead and answered `changed`/`ok` on
several of these tasks, or failed with its own wording.

## Why

`plugins/xml.cr`'s `evaluate_xpath` passed the mapping straight to the
evaluator, which resolves an unknown prefix to the empty namespace the way
libxml2 never does. The check now runs before parsing/evaluation, so every
path sees lxml's exact TypeError text through the same wrappers real wraps it
in (only set_target_inner and delete_xpath_target catch it; the rest reach
AnsibleModule's top-level handler).

## Fixture

`ns.xml`/`x.xml` are the case's own scratch documents. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6 +
community.general 12.5.0.
