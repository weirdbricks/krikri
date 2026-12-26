# djzager.hello_world_k8s: Get information about the cluster

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #3548
- role: djzager.hello_world_k8s
- round dir: /home/labros/git_work/krikri-role-tester/logs___1798239563/djzager_hello_world_k8s
- phase: cold (block 4)
- task: Get information about the cluster
- divergence: bytes differ (1478 B ansible, 1181 B krikri)
- first differing line:

  ```
  ansible: [ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' failed: Requires the Kubernetes Python client. Try `pip install kubernetes`. Detail: No module named 'kubernetes'
  krikri:  [ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' was not found.
  ```

- round versions: krikri 0.9.4224, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/3548-djzager-hello-world-k8s-get-information-about-the-cluster

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/djzager.hello_world_k8s/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/djzager.hello_world_k8s/tasks/main.yml:3`; its parameters are
verbatim, so any role variables they reference are not defined here.

The kubernetes.core 6.6.0 lookup plugin and its `module_utils` are in `envcoll/`
(`env.txt` puts it on `ANSIBLE_COLLECTIONS_PATH`), so the replay does not depend
on the host having that collection: without it real ansible says the plugin was
not found, which `3548-missing-collection-lookup` covers.

## Divergent block

### ansible

```
TASK [Get information about the cluster] ***************************************
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' failed: Requires the Kubernetes Python client. Try `pip install kubernetes`. Detail: No module named 'kubernetes'

Task failed.
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:3:3

1 ---
2
3 - name: "Get information about the cluster"
    ^ column 3

<<< caused by >>>

Finalization of task args for 'ansible.builtin.set_fact' failed.
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:4:3

2
3 - name: "Get information about the cluster"
4   set_fact:
    ^ column 3

<<< caused by >>>

Error while resolving value for 'api_groups': The lookup plugin 'k8s' failed: Requires the Kubernetes Python client. Try `pip install kubernetes`. Detail: No module named 'kubernetes'
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:5:17

3 - name: "Get information about the cluster"
4   set_fact:
5     api_groups: "{{ lookup('k8s', cluster_info='api_groups') }}"
                  ^ column 17

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' failed: Requires the Kubernetes Python client. Try `pip install kubernetes`. Detail: No module named 'kubernetes'"}

```

### krikri

```
TASK [Get information about the cluster] ***************************************
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' was not found.

Task failed.
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:3:3

1 ---
2
3 - name: "Get information about the cluster"
    ^ column 3

<<< caused by >>>

Finalization of task args for 'ansible.builtin.set_fact' failed.
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:4:3

2
3 - name: "Get information about the cluster"
4   set_fact:
    ^ column 3

<<< caused by >>>

Error while resolving value for 'api_groups': The lookup plugin 'k8s' was not found.
Origin: <WORK>/roles/djzager.hello_world_k8s/tasks/main.yml:5:17

3 - name: "Get information about the cluster"
4   set_fact:
5     api_groups: "{{ lookup('k8s', cluster_info='api_groups') }}"
                  ^ column 17

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'api_groups': The lookup plugin 'k8s' was not found."}

```
