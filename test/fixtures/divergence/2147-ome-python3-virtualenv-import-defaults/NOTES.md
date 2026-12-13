# #2147 - ome.omero_server: a static import_role's defaults must be play-wide

- Issue: https://github.com/weirdbricks/krikri/issues/2147
- Role: `ome.omero_server` (rocky), round round29935263, phase cold + warm
- Class: behavioural (krikri failed a task real ansible ran)

**What diverged.** `ome.python3_virtualenv`'s first task,
`python venv | check if the venv3 dir exists`
(`stat: path: "{{ virtualenv_basedir }}/{{ env_name }}"`), was `ok` under
real ansible and fatal under krikri:

    [ERROR]: Task failed: Finalization of task args for
    'ansible.builtin.stat' failed: Error while resolving value for 'path':
    'omero_common_basedir' is undefined

Killing that one task killed the remaining ~55 tasks of the run.

**Why.** `ome.omero_server/tasks/pre-tasks.yml` imports the two roles
that supply the chain: `ome.omero_common` (whose
`defaults/main.yml` defines `omero_common_basedir`) and then
`ome.python3_virtualenv` with `vars: {virtualenv_basedir: "{{
omero_server_basedir }}"}`. `omero_server_basedir` is
`"{{ omero_common_basedir }}/server"`, so resolving the stat's `path:`
needs a default that lives in a role the play never lists under
`roles:` - the file's own comment says as much ("omero_common must be
imported to prevent undeclared variable failure").

Ansible compiles a static `import_role:` into the play's own role list,
so that role's `defaults/main.yml` (and every role its
`meta/main.yml` pulls in) lands in the play-wide defaults layer, just
like a `roles:` entry's - visible to every task in the play, including
ones that run before the import. krikri only published the
`roles:` entries' defaults there, so an imported role's default
resolved inside that role alone.

**Fixture.** `ome.omero_server` + `ome.omero_common` +
`ome.python3_virtualenv` from the round, trimmed to the chain that
matters (the imported `ome.omero_common` defaults, the `pre-tasks.yml`
imports, and the failing `stat` task verbatim). Everything else in
these roles installs packages or pips into the venv, which the corpus
may not do; the static-import `include_tasks` line and the play's
`roles: [ome.omero_server]` shape are the round's own.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
