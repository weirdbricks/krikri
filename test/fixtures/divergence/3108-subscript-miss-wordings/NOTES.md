# 3108 - subscript miss wordings for computed/float keys and scalar bases

- Issue: https://github.com/weirdbricks/krikri/issues/3108
- Source: kpg batch 3108-a probe (p5_subscripts), "dict/list subscripts" axis
- Class: tier-1 behaviour (task failure text)

`lst[d.a.b[1]]` (a COMPUTED out-of-range index) words "object of type
'list' has no attribute 20" in ansible and used to surface the engine's
own "line 1: list object has no element 20" in krikri; `s[10]` (an int
index on a string) and `lst[1.0]` (a float index) failed with "'s' is
undefined"/"'lst' is undefined" instead of real's "object of type
'str'/'list' has no attribute 10/1.0"; and `d['a']['b'][1][0]` (a scalar
reached mid-chain) reported the root name as undefined where real blames
the tagged int it reached ("..._AnsibleTaggedInt object has no element
0"). The miss walk in `VarSubstitutor.bracket_index_failure_message` now
holds computed and float keys and walks scalar bases, wording every miss
through the same falsy-key/truthy-key split the structured key walker
uses (issue #3108, live-verified vs 2.21.6).
