# #2351 - synchronize's relative src: in a role with no files/ dir

- Issue: https://github.com/weirdbricks/krikri/issues/2351
- Role: `tinyblargon.docker_deploy` (round round29940664), task "Copy the
  deployment" (`tasks/up.ansible.yml`)

**What diverged.** The task's `src: "{{ docker_deploy_source }}/"` renders to
`docker-deploy/`, and the role ships no `files/` dir. Real's synchronize
action plugin munges a local relative src through `_get_absolute_path` ->
`path_dwim_relative(<role>, 'files', src)`: its candidate list never depends
on `<role>/files/` existing, and when nothing on the list exists it returns
the LAST candidate, `path_dwim(src)` - the loader basedir joined with the
still-relative src. krikri's executor-side dwim early-returned whenever
`role_files_dir` was nil, so the src reached the rsync invocation still
relative and the failed task's `cmd` named `docker-deploy/` where
ansible-playbook named `<playbook dir>/docker-deploy/`.

**Fixture.** The role's own `up.ansible.yml` task list, trimmed to the two
tasks the trigger needs (the `apt:` task installs packages on a real host and
is irrelevant here), with `become:` dropped because the replay host has no
sudo, and `docker_deploy_destination` pointed at
`{{ playbook_dir }}/deployment-dest` so the created directory stays inside the
case's scratch tree. `docker_deploy_rsync_opts` keeps the role's own
`--exclude="*.example"`, so the recorded `cmd` carries the same flag set the
round's diff showed. rsync fails on the nonexistent src either way, which is
what prints the `cmd` the two engines disagreed on.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`, from this directory.
