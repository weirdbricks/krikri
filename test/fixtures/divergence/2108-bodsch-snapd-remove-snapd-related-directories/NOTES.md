# bodsch.snapd: remove snapd-related directories

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2108
- role: bodsch.snapd
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796067942/bodsch_snapd
- phase: cold (block 17)
- task: remove snapd-related directories
- divergence: task results differ: ansible=[changed,changed,ok,ok,ok,ok,ok] krikri=[changed,changed,changed,changed,changed,changed,ok]
- first differing line:

  ```
  ansible: changed: [localhost] => (item=/run/snapd-snap.socket)
  krikri:  changed: [localhost] => (item=/etc/apt/apt.conf.d/20snapd.conf)
  ```

- round versions: krikri 0.9.3303, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/2108-bodsch-snapd-remove-snapd-related-directories

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/bodsch.snapd/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/bodsch.snapd/tasks/main.yml:116`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [remove snapd-related directories] ****************************************
changed: [localhost] => (item=/run/snapd-snap.socket)
changed: [localhost] => (item=/run/snapd.socket)
ok: [localhost] => (item=/etc/apt/apt.conf.d/20snapd.conf)
ok: [localhost] => (item=/snap)
ok: [localhost] => (item=/var/cache/snapd)
ok: [localhost] => (item=/var/lib/snapd)
ok: [localhost] => (item=/var/snap)

```

### krikri

```
TASK [remove snapd-related directories] ****************************************
changed: [localhost] => (item=/etc/apt/apt.conf.d/20snapd.conf)
changed: [localhost] => (item=/run/snapd-snap.socket)
changed: [localhost] => (item=/run/snapd.socket)
changed: [localhost] => (item=/snap)
changed: [localhost] => (item=/var/cache/snapd)
changed: [localhost] => (item=/var/lib/snapd)
ok: [localhost] => (item=/var/snap)

```
