# 2575 - mysql_user priv: type check before connecting

- Issue: https://github.com/weirdbricks/krikri/issues/2575
- Module: `ansible.mysql.mysql_user` (ansible.mysql 5.2.0,
  ansible-core 2.21.6)

## What diverged

`priv:` is `type='raw'` in mysql_user's argument spec, and its body starts
with

```python
if priv and not isinstance(priv, (str, dict)):
    module.fail_json(msg="priv parameter must be str or dict but %s was passed" % type(priv))
```

before the driver gate and any connection attempt. krikri stringified the
value (`[a, b]` became the comma join `a,b`, an int its digits) and connected,
so real reported the type rejection while krikri reported the connection
failure (or, with a live server, actually ran the task). A falsy non-string
(`0`, `false`, `[]`) passes real's check and fails later in
`privileges_unpack`; this case deliberately exercises only the truthy shapes
whose message real prints.

## What this case pins

Every task dials `127.0.0.1:33399` (nothing listening). The three non-string
tasks pin real's exact `<class 'int'>`/`<class 'list'>`/`<class 'bool'>`
messages; the last task proves a string `priv:` is still allowed through to
the connection attempt.

The container's native shape only survives krikri's strings-only wire because
`playbook_parser.cr` marks a list/dict `priv:` as a native param (a list of
plain strings would otherwise be indistinguishable from `"a,b"`).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
