# #2943 - sorrowless.mariadb: warning Origin named the task's `name:` not the apt param

- Issue: https://github.com/weirdbricks/krikri/issues/2943
- Role: `sorrowless.mariadb` (round `round29955594`, check phase)
- Class: check-mode output gap (warning Origin line/column)

**What diverged.** The role's install task is `apt:` with `name: "{{ query(
'flattened', ['{{ mariadb_base_packages }}', '{{ mariadb_packages }}']) }}"`
under a task that also carries a task-level `name:`. ansible-core's embedded
constant warning originates at the templated module param's VALUE position
(install.yml:45:15), but krikri resolved the colliding `name:` key to the
task's own `name:` line above it (install.yml:43:13), so the warning block
differed byte for byte.

**Fixture.** The failing apt task with its package lists adapted to packages
this box has (`bash`, `coreutils`); the multiline query and the task/module
`name:` collision are the issue's shape. `flags.txt` runs it in `--check`
mode as the round did.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
