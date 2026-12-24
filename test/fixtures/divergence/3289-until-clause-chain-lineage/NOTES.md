# #3289 - an until: non-boolean failure's chain drops the clause lineage

- Issue: https://github.com/weirdbricks/krikri/issues/3289
- Class: output gap - the [ERROR] chain's first and third stanzas lost the
  ` at '<file>:line:col'` lineage clause

**What diverged.** A task whose `until:` condition is a bare runtime value
with no recorded file origin (`until: inventory_hostname`, a non-boolean
`str`) fails with real's clause-labelled conditional error. Real prints the
clause's own value position (`<WORK>/playbook.yml:10:14`) in every stanza -
the `[ERROR]` line, the caused-by detail and the fatal `msg`.

krikri's fatal `msg` carried the position (the `when_error_result` path
forwarded `clause_key: "until"`), but the `[ERROR]` chain built by
`emit_when_error_chain` called `decorate_conditional_value_origin` without
`clause_key`/`clause_raw`, so the message it decorated fell back to the
`when:` shape and could not locate the `until:` token. The chain's `[ERROR]`
line and third `<<< caused by >>>` stanza printed the bare
"Conditional result (True) was derived from value of type 'str'." without
the ` at '<WORK>/playbook.yml:10:14'` clause.

**Fix.** `emit_when_error_chain` forwards `clause_key`/`clause_raw` to
`decorate_conditional_value_origin`, so the chain's lineage decoration uses
the `until:` clause and its value token like the fatal-result path already
did.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
