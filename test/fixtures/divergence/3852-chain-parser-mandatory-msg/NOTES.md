# 3852 - the hand-rolled mandatory chain text returns the msg argument verbatim

- Issue: https://github.com/weirdbricks/krikri/issues/3852
- Class: filter behavior (split from #3845; no role - the issue's minimal
  playbook, extended with the `true`, `''` and msg-variable shapes the issue
  names, all verbatim otherwise)

## What diverged

ansible-core's `mandatory` filter tests `msg is not None` and raises
`to_text(msg)` - and Jinja EVALUATES the msg argument before the filter runs,
so `mandatory(false)` fails with `False` (Python's spelling), `mandatory(true)`
with `True`, `mandatory('')` with the `AnsibleError.__init__` empty-message
fallback `Unexpected AnsibleTemplatePluginError error.`, and `mandatory(msg_var)`
with the variable's VALUE. The engine side of `mandatory` was fixed by #3845
(the `3845-mandatory-false-msg` case), but the hand-rolled chain parser
(`VariableSubstitutor`'s `mandatory_filter_error`, reached when a plain
undefined variable feeds `| mandatory(...)`) parsed the msg argument out of the
chain SOURCE TEXT and returned it verbatim:

- real 2.21.6: `The filter plugin 'ansible.builtin.mandatory' failed: False`
- krikri:       `The filter plugin 'ansible.builtin.mandatory' failed: false`

(and `true` -> `true`, `''` -> nothing, `msg_var` -> `msg_var`).

## Fixture

The issue's minimal playbook plus the three sibling shapes it names. Each task
is a plain undefined source (`nothere`) piped through `mandatory` with a
different msg argument, so every one goes through the chain parser.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. Every task carries `ignore_errors: true`, so the play
completes and real exits 0 - no exit_code.txt. `env.txt` pins
`PYTHONWARNINGS=ignore` for the capture box's CryptographyDeprecationWarning
noise (same as the 3845 case), which is capture-machine noise, not behaviour.