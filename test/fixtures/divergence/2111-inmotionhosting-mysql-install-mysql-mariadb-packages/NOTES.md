# inmotionhosting.mysql: Install MySQL/MariaDB packages.

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2111
- role: inmotionhosting.mysql
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796067942/inmotionhosting_mysql
- phase: warm (block 14)
- task: Install MySQL/MariaDB packages.
- divergence: task results differ: ansible=[ok] krikri=[changed]
- first differing line:

  ```
  ansible: ok: [localhost]
  krikri:  changed: [localhost]
  ```

- round versions: krikri 0.9.3303, ansible-playbook [core 2.21.6]
- live: package changes host state (needs a real host)

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

This case cannot run in-process, so `live/cases.txt` carries its row for
a real-host round instead of a replay; `task.yml` is the task to run there.
The task body was lifted verbatim from `work/roles/inmotionhosting.mysql/tasks/main.yml:8`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Install MySQL/MariaDB packages.] *****************************************
ok: [localhost]

```

### krikri

```
TASK [Install MySQL/MariaDB packages.] *****************************************
changed: [localhost]

```
