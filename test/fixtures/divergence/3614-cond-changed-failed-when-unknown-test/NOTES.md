# #3614 - changed_when/failed_when unknown test crashes instead of failing the task

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: a changed_when: or failed_when: expression naming an unregistered
  test (`1 is nosuchtest`) must fail that task with Ansible's
  `Syntax error in expression: No test named 'nosuchtest'.` clause chain
  and continue under ignore_errors:, not abort the run with a Crystal
  exception.

**What diverged.** EvaluateChangedFailedWhenClause did not rescue
VariableSubstitutor::UnknownTestError, so the unknown test escaped the task
result pipeline and terminated krikri-playbook.
