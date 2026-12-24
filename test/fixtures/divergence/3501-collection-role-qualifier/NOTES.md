# 3501 - role-qualified notify to a collection role's handler

- Issue: https://github.com/weirdbricks/krikri/issues/3501

`search_handlers_by_notification` compares the notification with
`get_name(include_role_fqcn=False)` and `get_name(include_role_fqcn=True)`,
so `r1 : restart svc` and `ns.col.r1 : restart svc` both reach the handler
of collection role `ns.col.r1`. Matching only the full name aborted the
play on the short form.

`expected.out` was captured from real ansible-core 2.21.6.
