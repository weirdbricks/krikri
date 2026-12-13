# #2692 - module_defaults entries replace, not merge, per module

- Issue: https://github.com/weirdbricks/krikri/issues/2692
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

Real keeps each scope's `module_defaults` as a list ordered outermost-first and
folds it with `dict.update(defaults)` in
`ansible/executor/module_common.py::_get_action_arg_defaults`. Because
`dict.update` swaps each module's WHOLE argument dict, a nearer scope's entry for
a module replaces the outer one wholesale; it is not merged argument by
argument.

krikri merged per argument, so stale outer arguments survived. In the reported
repro the play supplied `debug: {verbosity: 2}` and the block supplied
`debug: {msg: FROM_BLOCK}`: krikri carried `{verbosity: 2, msg: FROM_BLOCK}` and
skipped the task at display verbosity 0, where real ran it and printed
`"msg": "FROM_BLOCK"`.

## Case

Five plays pin the whole precedence rule, each verified against real:

- play + block (the reported repro)
- play + block + nested block
- play + task
- block + task
- two different modules in different scopes still combine (one dict per module)

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2692-module-defaults-replace-per-module`,
never from krikri's own output.
