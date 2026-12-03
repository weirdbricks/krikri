# RedHatOfficial.rhel9_cis_server_l1: Verify nftables Service is Disabled - Disable Socket nftables

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2270
- role: RedHatOfficial.rhel9_cis_server_l1
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796291585/RedHatOfficial_rhel9_cis_server_l1
- phase: cold (block 46)
- task: Verify nftables Service is Disabled - Disable Socket nftables
- divergence: task results differ: ansible=[skipping] krikri=[fatal]
- first differing line:

  ```
  ansible: skipping: [localhost]
  krikri:  [ERROR]: Task failed: Module failed: Could not find the requested service nftables.socket: host
  ```

- round versions: krikri 0.9.3420, ansible-playbook [core 2.21.6]
- live: systemd changes host state (needs a real host)

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

This case cannot run in-process, so `live/cases.txt` carries its row for
a real-host round instead of a replay; `task.yml` is the task to run there.
The task body was lifted verbatim from `work/roles/RedHatOfficial.rhel9_cis_server_l1/tasks/main.yml:951`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Verify nftables Service is Disabled - Disable Socket nftables] ***********
skipping: [localhost]

```

### krikri

```
TASK [Verify nftables Service is Disabled - Disable Socket nftables] ***********
[ERROR]: Task failed: Module failed: Could not find the requested service nftables.socket: host
Origin: <WORK>/roles/RedHatOfficial.rhel9_cis_server_l1/tasks/main.yml:951:5

949     failed_when: socket_file_exists.rc not in [0, 1]
950     check_mode: false
951   - name: Verify nftables Service is Disabled - Disable Socket nftables
        ^ column 5

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Could not find the requested service nftables.socket: host"}

```
