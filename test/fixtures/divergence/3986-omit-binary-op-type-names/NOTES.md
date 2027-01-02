# 3986 - omit binary-op operand type names

- Issue: https://github.com/weirdbricks/krikri/issues/3986
- Source: audit sweep of src/krikri/variable_substitutor/omit_value.cr and the hand-rolled ExpressionEvaluator; no role
- Class: tier-1 behaviour (template error wording)

`_OmitType` has no arithmetic methods, so the TypeError comes from the other
operand's dunder returning NotImplemented and CPython's generic wording, which
names each operand's runtime class.

markupsafe's `Markup.__add__`/`__radd__` return NotImplemented for `_OmitType`,
so `('a' | safe) + omit` and `omit + ('a' | safe)` use the generic "unsupported
operand type(s) for +" wording naming `Markup` (not the concat wording for
`str`). Playbook-sourced variables arrive as ansible's datatagged/lazy classes,
so `omit + mystr` names `_AnsibleTaggedStr`, `omit * myint` names
`_AnsibleTaggedInt`, and `omit + mydict` names `_AnsibleLazyTemplateDict`.

krikri used the engine's collapsed `type_label` in `OmitValue` (Markup -> str,
tagged values dropped), and its concat branch fired for Markup as if it were a
plain str. The hand-rolled `ExpressionEvaluator` owns simple `{{ }}` binary
expressions and lost the same runtime classes in its JSON operand store (and
also routed Markup into the concat branch); both paths now name the runtime
class for omit operand errors.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
