# #3614 - changed_when/failed_when reject non-all-template delimiters

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: a changed_when:/failed_when: expression that embeds template
  delimiters inside operator text (`{{ false }} == false`) must fail with
  Ansible's `Syntax error in expression. Template delimiters are not
  supported in expressions: expected token ':', got '}'` clause chain.

**What diverged.** The clause was rendered as a template before evaluation,
so the delimiters disappeared and the expression evaluated instead of being
rejected at compile time.
