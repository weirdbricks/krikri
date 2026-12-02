# Rheinwerk.update_scollector_config: Create external collectors

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2201
- role: Rheinwerk.update_scollector_config
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796193418/Rheinwerk_update_scollector_config
- phase: cold (block 7)
- task: Create external collectors
- divergence: bytes differ (895 B ansible, 883 B krikri)
- first differing line:

  ```
  ansible: failed: [localhost] (item=sample_metric.sh) => {"_update_scollector_config_index": 0, "ansible_loop_var": "_update_scollector_config_index", "changed": false, "msg": "Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller."}
  krikri:  failed: [localhost] (item=None) => {"_update_scollector_config_index": 0, "ansible_loop_var": "_update_scollector_config_index", "changed": false, "msg": "Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller."}
  ```

- round versions: krikri 0.9.3370, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/2201-rheinwerk-update-scollector-config-create-external-collectors

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/Rheinwerk.update_scollector_config/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/Rheinwerk.update_scollector_config/tasks/main.yml:36`. Its parameters reference the role's own `_scollector` dict, so the play loads `roles/Rheinwerk.update_scollector_config/defaults/main.yml` through `vars_files:` rather than running the role: the role's earlier tasks create `/usr/share/external_collectors`, which needs root.

The earlier capture of this case (task only, no `vars_files:`) pinned `'_scollector' is undefined` instead - the loop never ran, so the item label divergence could not show.

## Root cause

`loop_control.label` was rendered against a context that bound the raw LOOP value under `item`, then skipped the task's own `vars:` entry named `item`. Real ansible binds the loop value only under a custom `loop_var` name (`_update_scollector_config_index` here), so this task's `vars: item: "{{ ...collectors[index] }}"` is what its label reads. krikri's label therefore read `.filename` off the Integer index, failed to template, and fell back to `(item=None)`.

## Divergent block

### ansible

```
TASK [Create external collectors] **********************************************
[ERROR]: Task failed: Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller.

Task failed.
Origin: <WORK>/roles/Rheinwerk.update_scollector_config/tasks/main.yml:36:7

34
35     # The collector templates read the entry as item, so the task sets item from the index
36     - name: Create external collectors
         ^ column 7

<<< caused by >>>

Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller.

failed: [localhost] (item=sample_metric.sh) => {"_update_scollector_config_index": 0, "ansible_loop_var": "_update_scollector_config_index", "changed": false, "msg": "Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller."}

```

### krikri

```
TASK [Create external collectors] **********************************************
[ERROR]: Task failed: Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller.

Task failed.
Origin: <WORK>/roles/Rheinwerk.update_scollector_config/tasks/main.yml:36:7

34
35     # The collector templates read the entry as item, so the task sets item from the index
36     - name: Create external collectors
         ^ column 7

<<< caused by >>>

Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller.

failed: [localhost] (item=None) => {"_update_scollector_config_index": 0, "ansible_loop_var": "_update_scollector_config_index", "changed": false, "msg": "Could not find or access '/etc/ansible/templates/external_collectors/sample_metric.sh.j2' on the Ansible Controller."}

```
