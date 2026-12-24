# #3458 - become_user keyword chain: colon vs period form

- Issue: https://github.com/weirdbricks/krikri/issues/3458
- Modules: none (the failure is in the keyword's own template, before the
  command module runs)
- Class: none - a regression pin. Real ansible-core 2.21.6 and krikri
  already agree on this shape; nothing diverged.

**What the issue reported.** `become_user_keyword_order_test.cr` expected
`Error processing keyword 'become_user'.` (period form) while the issue
said the engine printed the colon form in both chain segments. Real
ansible prints the colon form only on the `[ERROR]` headline and the
`fatal:` line. The middle link of the chain - the keyword's own
`become_user: "{{ ihs_user }}"` value, which routes through `ihs_user`
to the undefined `ibm_user` - is the period form, and the innermost link
is the bare `'ibm_user' is undefined`. The period-form expectation is the
correct one; krikri matches it.

**Fixture.** A plain task whose `become_user:` reaches an undefined
variable through a play `vars:` indirection, with the command module's
own argument also undefined (`iim_path`), so the keyword error must win
over the module's finalization error. `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
