# stylers.ansible-gitlab-runner: (Unix) Register GitLab Runner

The role's looped `include_tasks:` is skipped by its `when:` under
`no_log: "{{ gitlab_runner_no_log_secrets | default(omit) }}"`. Real
ansible-playbook's default callback raises exporting that skip result (the
`no_log` stored on the pre-keyword result is the omit sentinel), so the task
prints its banner and NO result line at all - only the two dispatch-failure
warnings, one for the item hook and one for the task's aggregate.

- issue: #2378
- role: stylers.ansible-gitlab-runner 1.6.56 (ubuntu, round 29941719)
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796496870/stylers_ansible-gitlab-runner
- phase: cold (block 33)
- task: tasks/main-unix.yml:27 `(Unix) Register GitLab Runner`
- divergence: krikri printed `skipping: [testhost] => (item=None) ` and a
  trailing `skipping: [testhost]`; real prints neither.

## Corpus fit

`playbook.yml` is the role's own task, verbatim, adapted only to run against
localhost: its `loop:` iterates the role's default runner and the empty
`gitlab_runner_registration_token` makes the `when:` false. The include never
executes, so `register-runner.yml` is a stub. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.

The dispatch-failure warnings land after the recap in the transcript because
they go to stderr, which `Krikri::DivergenceTranscript` appends to stdout.
