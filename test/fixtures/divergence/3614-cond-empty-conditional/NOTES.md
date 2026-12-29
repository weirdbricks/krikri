# #3614 - empty changed_when/failed_when/until clauses use the empty-conditional chain

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: empty or whitespace-only changed_when:, failed_when: and until:
  clauses must report `Empty conditional expressions are not allowed.`
  with the three-record clause chain, the clause value Origin and the
  ALLOW_BROKEN_CONDITIONALS hint.

**What diverged.** The clauses were passed through conditional evaluation as
an empty expression and reported `Error while evaluating conditional: '' is
undefined` instead of Ansible's empty-conditional wording.
