# arillso.traefik: setup | create traefik directory

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2031
- role: arillso.traefik
- round dir: /home/labros/git_work/krikri-role-tester/logs___1795945091/arillso_traefik
- phase: cold (block 11)
- task: setup | create traefik directory
- divergence: bytes differ (590 B ansible, 591 B krikri)
- first differing line:

  ```
  ansible: failed: [localhost] (item=/etc/traefik/) => {"ansible_loop_var": "item", "changed": false, "gid": 0, "group": "root", "item": "/etc/traefik/", "mode": "0755", "msg": "chgrp failed: failed to look up group docker", "owner": "root", "path": "/etc/traefik", "size": 4096, "state": "directory", "uid": 0}
  krikri:  failed: [localhost] (item=/etc/traefik/) => {"ansible_loop_var": "item", "changed": false, "gid": 0, "group": "root", "item": "/etc/traefik/", "mode": "0755", "msg": "chgrp failed: failed to look up group docker", "owner": "root", "path": "/etc/traefik/", "size": 4096, "state": "directory", "uid": 0}
  ```

- round versions: krikri 0.9.3257, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

krikri's replay (`test/integration/divergence_corpus_test.cr`) compares a case's
whole transcript, and only real ansible may produce one
(`test/fixtures/divergence/README.md`). Capture it from this directory with the
checkout's capture tool (`bin/krikri-capture-case`, or its predecessor
`scripts/capture_divergence_case.sh`):

    bin/krikri-capture-case test/fixtures/divergence/2031-arillso-traefik-setup-create-traefik-directory

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/arillso.traefik/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/arillso.traefik/tasks/1_setup.yml:2`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [setup | create traefik directory] ****************************************
[ERROR]: Task failed: Module failed: chgrp failed: failed to look up group docker
Origin: <WORK>/roles/arillso.traefik/tasks/1_setup.yml:2:3

1 ---
2 - name: setup | create traefik directory
    ^ column 3

failed: [localhost] (item=/etc/traefik/) => {"ansible_loop_var": "item", "changed": false, "gid": 0, "group": "root", "item": "/etc/traefik/", "mode": "0755", "msg": "chgrp failed: failed to look up group docker", "owner": "root", "path": "/etc/traefik", "size": 4096, "state": "directory", "uid": 0}

```

### krikri

```
TASK [setup | create traefik directory] ****************************************
[ERROR]: Task failed: Module failed: chgrp failed: failed to look up group docker
Origin: <WORK>/roles/arillso.traefik/tasks/1_setup.yml:2:3

1 ---
2 - name: setup | create traefik directory
    ^ column 3

failed: [localhost] (item=/etc/traefik/) => {"ansible_loop_var": "item", "changed": false, "gid": 0, "group": "root", "item": "/etc/traefik/", "mode": "0755", "msg": "chgrp failed: failed to look up group docker", "owner": "root", "path": "/etc/traefik/", "size": 4096, "state": "directory", "uid": 0}

```
