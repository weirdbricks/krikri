# andrelohmann.gitlab: Apt | Add gitlab-ee repo

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #3099
- role: andrelohmann.gitlab
- round dir: /home/labros/git_work/krikri-role-tester/logs___1797678422/andrelohmann_gitlab
- phase: cold (block 8)
- task: Apt | Add gitlab-ee repo
- divergence: task results differ: ansible=[changed] krikri=[fatal]
- first differing line:

  ```
  ansible: changed: [localhost]
  krikri:  [ERROR]: Task failed: Module failed: Failed to import the required Python library (python3-debian) on <HOST>'s Python /usr/bin/python3.12. Please read the module documentation and install it in the appropriate location. If the required library is installed, but Ansible is using the wrong Python interpreter, please consult the documentation on ansible_python_interpreter: No module named 'debian'
  ```

- round versions: krikri 0.9.3984, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/3099-andrelohmann-gitlab-apt-add-gitlab-ee-repo

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/andrelohmann.gitlab/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/andrelohmann.gitlab/tasks/gitlab_ee.yml:10`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Apt | Add gitlab-ee repo] ************************************************
changed: [localhost]

```

### krikri

```
TASK [Apt | Add gitlab-ee repo] ************************************************
[ERROR]: Task failed: Module failed: Failed to import the required Python library (python3-debian) on <HOST>'s Python /usr/bin/python3.12. Please read the module documentation and install it in the appropriate location. If the required library is installed, but Ansible is using the wrong Python interpreter, please consult the documentation on ansible_python_interpreter: No module named 'debian'
Origin: <WORK>/roles/andrelohmann.gitlab/tasks/gitlab_ee.yml:10:3

 8     force: true
 9
10 - name: Apt | Add gitlab-ee repo
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to import the required Python library (python3-debian) on <HOST>'s Python /usr/bin/python3.12. Please read the module documentation and install it in the appropriate location. If the required library is installed, but Ansible is using the wrong Python interpreter, please consult the documentation on ansible_python_interpreter"}

```
