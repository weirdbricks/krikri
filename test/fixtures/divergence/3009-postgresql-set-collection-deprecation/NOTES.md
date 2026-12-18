# #3009 - community.postgresql.postgresql_set load-time deprecation warning

- Issue: https://github.com/weirdbricks/krikri/issues/3009
- Role: dirkcaumueller.postgresql (ubuntu), round round29959446
- Class: output gap - cold and warm PLAY RECAP bytes differ.

## What diverged

community.postgresql 4.2.0's `meta/runtime.yml` deprecates `postgresql_set`
in favor of `postgresql_alter_system` (removal 5.0.0). The role's
"Pre-configure postgresql" task writes the bare `postgresql_set:` spelling,
and ansible-core resolves it to the collection FQCN at task-load time and
prints the plugin loader's `[DEPRECATION WARNING]` block with a position-less
`Origin: <unknown>` and the resolved FQCN as its excerpt. krikri's baked
collection-redirect deprecation table had no entry for postgresql_set, so the
warning was missing.

## The case

The role's "Pre-configure postgresql" task YAML verbatim, with the role's
defaults as play vars. In the round the play failed at an earlier install task
and never reached this one, but both engines still parse it and real warns at
load time; `when: false` keeps the localhost replay from touching PostgreSQL.
`expected.out` is real ansible-playbook 2.21.6's transcript.
