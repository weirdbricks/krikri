# stylers.ansible-gitlab-runner: labelling a skipped looped include

The role's looped `include_tasks:` is skipped by its `when:` under
`no_log: "{{ gitlab_runner_no_log_secrets | default(omit) }}"`, so real
ansible-playbook's default callback raises exporting the skip result (the
`no_log` stored on the pre-keyword result is the omit sentinel). #2378
modelled the missing result lines; what that fix left behind is the OTHER
thing real only produces while displaying that line: the item's own label.
Real resolves a loop item's label from the display it never reaches, so the
INJECT_FACTS_AS_VARS block the label read trips does NOT appear either -
krikri printed it, Origin'd at `loop_var:` (main-unix.yml:35:15).

- issue: #2384 (split off #2378)
- role: stylers.ansible-gitlab-runner 1.6.56 (ubuntu, round 29941719)
- phase: cold (block 33, task tasks/main-unix.yml:27)
- divergence: krikri printed a second INJECT_FACTS_AS_VARS block

## Corpus fit

`playbook.yml` is the role's own task and default runner list, adapted only
to run against localhost; the empty `gitlab_runner_registration_token`
makes the `when:` false, so the include never executes and
`register-runner.yml` is a stub. The item's `name:` keeps the role's own
`"{{ ansible_hostname }}"` template, which is what makes the item carry a
deprecated-fact value and so what makes real (and krikri) consider the label
read at all. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6.

The dispatch-failure warnings land after the recap because they go to
stderr, which `Krikri::DivergenceTranscript` appends to stdout.
