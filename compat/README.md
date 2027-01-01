# Ansible compatibility harness

Runs a set of small Ansible playbooks against both real `ansible-playbook` and
`bin/krikri-playbook`, each in its own fresh container, and compares the
outcome.

## What it compares

For every playbook under `compat/playbooks/*.yml` it runs both engines in
separate throwaway containers and diffs:

- exit status (success vs failure)
- the final state of `/work`: every file's md5 and every directory
- the `compatuser`/`compatgroup` passwd/group entries, for the user/group
  playbook

Raw stdout is not compared, since the two tools format their output
differently. The target system state is the signal: identical end state means
identical behavior regardless of logging.

## Running it

```
crystal run compat/run.cr
```

Requires `docker` or a docker-compatible CLI (e.g. podman with the docker
shim). The first run builds `compat/Dockerfile` from source (a few minutes);
later runs reuse the layer cache unless sources change. Containers are
removed (`--rm`) after each playbook, so the harness can safely run real
mutations such as `useradd` and `mount` that the plain minitest suite only
exercises in `--check` mode.

## Coverage

43 playbooks, one per module/feature area:

| Playbook | Covers |
| --- | --- |
| `01-debug-and-copy` | `debug`, `copy` |
| `02-file-states` | `file` states |
| `03-lineinfile` | `lineinfile` |
| `04-loop` | `loop`/`with_items` |
| `05-user-group` | real `user`/`group` creation and modification |
| `06-block-rescue-always` | `block`/`rescue`/`always` |
| `07-until-retries` | `until`/`retries` |
| `08-cron` | `cron` (`cron_file:`) |
| `09-authorized-key` | `authorized_key` |
| `10-git` | `git` clone/checkout against a local fixture repo |
| `11-roles` | role resolution, dependencies, var precedence, handlers |
| `12-import-playbook` | `import_playbook:` |
| `13-import-tasks` | `import_tasks:` (static, with `vars:`) |
| `14-include-tasks` | `include_tasks:` (dynamic, `vars:`/`loop:`/`when:`) |
| `15-include-role` | `include_role:` (dynamic, looped) |
| `16-vault` | fully vault-encrypted playbook |
| `17-vault-inline` | inline `!vault`-tagged variable value |
| `18-stat` | `stat` facts written via `register:` + `{{ }}` |
| `19-find` | `find` patterns plus filter chaining |
| `20-archive` | `archive`, compared via archive listings/content |
| `21-unarchive` | `unarchive` extraction, idempotence, `exclude:`, `creates:` |
| `22-apt-repository` | add/remove/rerun of `apt_repository` |
| `23-yum-repository` | add/update/remove of `yum_repository` |
| `24-sysctl` | `sysctl` against a throwaway `sysctl_file:` |
| `25-mount` | `mount` fstab entries against a throwaway `fstab:` |
| `26-firewalld` | `firewalld` offline/permanent rules |
| `27-set-fact` | `set_fact` types, overwrite, derived facts |
| `28-get-url` | `get_url` against a local http.server |
| `29-blockinfile` | `blockinfile` insert/update/remove |
| `30-uri` | `uri` against a local http.server |
| `31-assert` | passing/failing conditions and messages |
| `32-wait-for` | port states and path checks |
| `33-fetch` | default layout, `flat:`, missing source |
| `34-pause` | `seconds:`/`minutes:` and mutual exclusion |
| `35-mysql-db` | `mysql_db` dump/import/restore |
| `36-postgresql-db` | `postgresql_db` dump/import/restore |
| `37-become` | real privilege drop with `become`/`become_user` |
| `38-postgresql-privs` | table/schema/database grants and revokes |
| `39-batching` | SSH task batching (see below) |
| `40-cross-play-halt` | failed host stays halted in later plays |
| `41-task-vars` | task-level `vars:` |
| `42-cronvar` | `cronvar` with `cron_file:` |
| `43-apache2-module` | `apache2_module` enable/disable |

Playbooks run with `ansible_connection=local` inside the container. Two
use `--vault-password-file compat/vault_pass.txt`. Volatile artifacts (archive
binaries, database dumps) are deleted before the snapshot because they embed
timestamps; their content is compared another way instead.

## Batching playbook

`39-batching.yml` uses `hosts: bench`, which only resolves over SSH. Instead
of `docker exec`, `run.cr` starts a target container with `sshd` and a
controller container on a dedicated docker network, runs both engines from
the controller against the target, and snapshots the target's `/work`.
`compat/Dockerfile` bakes in `compat/batching_test_key` for that SSH
connection; it grants access to nothing outside these ephemeral containers.

## Not covered

- `apt`/`dnf`/`package`: needs a distro-specific image and a package mirror
- `service`: needs a running init system
- `ufw`: refuses to run in this container (even `ansible-playbook` fails the
  same way)
- `template`: not currently tested here

To extend, add a playbook under `playbooks/` and rerun.

## CI

Not wired into GitHub Actions: it needs a container runtime and takes several
minutes, and `.github/workflows/ci.yml` never invokes `compat/run.cr`. CI's
`build-and-test` job runs the build, the audit ledger check, the macOS
type-checks, the plugin-baseline load check, the minitest suite, the
release-build divergence-corpus replay and ameba; its `gates` job runs the
generator `--check` scripts, `minitest_stats.sh` and `deps_audit.sh --check`.
Run it manually when changing module behavior.
