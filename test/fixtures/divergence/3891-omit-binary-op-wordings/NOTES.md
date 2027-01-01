# 3891 - omit binary-op wordings and percent formatting

- Issue: https://github.com/weirdbricks/krikri/issues/3891
- Source: audit sweep of src/krikri/variable_substitutor/omit_value.cr (kind: engine); no role
- Class: tier-1 behaviour (template error wording / rendered value)

`'%s' % omit` and `'%r' % omit` use Python `%`-formatting, which renders the
object as `<<Omit>>`. krikri's `%` override dispatched host objects before the
string-format branch and raised `unsupported operand type(s) for %`.

A sequence operand in `*` (`'ab' * omit`, `omit * 'ab'`) fails through the
sequence's own repeat check with "can't multiply sequence by non-int of type
'_OmitType'", and `**` reports "unsupported operand type(s) for ** or pow()";
krikri emitted its generic operand wording for both. The same host-object
fallback now also words reflected bytes `+` as real's "can't concat _OmitType to
bytes" (latent - krikri has no bytes-producing template path yet).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
