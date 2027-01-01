# Issue #3903

https://github.com/weirdbricks/krikri/issues/3903

`ExpressionReadPaths#hash_membership_name` recognized only a bare-name dict
membership target, so chained targets like `d_chain.a` or `d_chain['a']` fell
through to a value read that rendered the target dict's members. Real
ansible-core 2.21.6 checks dictionary membership against keys only
(`_AnsibleLazyTemplateDict` has no `__contains__` override) and never renders
the member, so the failing `lookup('pipe', 'false')` inside `d_chain.a.k` is
not run and both forms return `True`; krikri rendered the member and returned
`undefined` for the expressions.
