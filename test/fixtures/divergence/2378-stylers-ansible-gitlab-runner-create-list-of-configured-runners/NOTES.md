# stylers.ansible-gitlab-runner: Create list of configured runners

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2378
- role: stylers.ansible-gitlab-runner
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796496870/stylers_ansible-gitlab-runner
- phase: cold (block 31)
- task: Create list of configured runners
- divergence: bytes differ (470 B ansible, 470 B krikri)
- first differing line:

  ```
  ansible: skipping: [localhost] => (item={"ConfigFile":"/etc/gitlab-runner/config.toml","level":"info","msg":"Listing configured runners","time":"2026-12-05T19:01:49.755195273Z"}) 
  krikri:  skipping: [localhost] => (item={"ConfigFile":"/etc/gitlab-runner/config.toml","level":"info","msg":"Listing configured runners","time":"2026-12-05T19:01:23.829960745Z"}) 
  ```

- round versions: krikri 0.9.3500, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/2378-stylers-ansible-gitlab-runner-create-list-of-configured-runners

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/stylers.ansible-gitlab-runner/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/stylers.ansible-gitlab-runner/tasks/list-configured-runners-container.yml:23`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Create list of configured runners] ***************************************
skipping: [localhost] => (item={"ConfigFile":"/etc/gitlab-runner/config.toml","level":"info","msg":"Listing configured runners","time":"2026-12-05T19:01:49.755195273Z"}) 
skipping: [localhost] => (item={"arch":"amd64","level":"info","msg":"Runtime platform","os":"linux","pid":5333,"revision":"ea3e7b9e","time":"2026-12-05T19:01:49.751781356Z","version":"19.6.2"}) 
skipping: [localhost]

```

### krikri

```
TASK [Create list of configured runners] ***************************************
skipping: [localhost] => (item={"ConfigFile":"/etc/gitlab-runner/config.toml","level":"info","msg":"Listing configured runners","time":"2026-12-05T19:01:23.829960745Z"}) 
skipping: [localhost] => (item={"arch":"amd64","level":"info","msg":"Runtime platform","os":"linux","pid":5387,"revision":"ea3e7b9e","time":"2026-12-05T19:01:23.828191431Z","version":"19.6.2"}) 
skipping: [localhost]

```
