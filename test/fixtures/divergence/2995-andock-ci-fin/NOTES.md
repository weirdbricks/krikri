# #2995 - andock-ci.fin undefined-variable chain loses its fourth stanza

- Issue: https://github.com/weirdbricks/krikri/issues/2995
- Role: andock-ci.fin (round `logs___1797490300/andock-ci_fin`)
- Class: output gap - the `'project_name' is undefined` definition stanza is
  missing from the task-arg finalization `[ERROR]` chain.

## What diverged

`path: "{{ environment_path }}"` reaches `project_name` through
`environment_path -> envs_path -> project_home`. Both `environment_path` and
`project_home` directly mention `project_name` and fail with the same message,
so the innermost-definition scan left two candidates and suppressed the
fourth stanza instead of following the chain through the intermediate
`envs_path` definition. Real ansible pins the stanza at `project_home` in
`defaults/main.yml:6:15`.

## The case

The role's `defaults/main.yml` and the failing first block task of
`tasks/main.yml`, verbatim, run against localhost with facts gathered (the
chain reads `ansible_env.HOME`). `expected.out` is real ansible-playbook
2.21.6's transcript.
