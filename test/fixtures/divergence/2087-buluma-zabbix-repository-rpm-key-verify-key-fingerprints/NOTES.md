# buluma.zabbix_repository: rpm-key | Verify key fingerprints

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2087
- role: buluma.zabbix_repository
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796038575/buluma_zabbix_repository
- phase: cold (block 17)
- task: rpm-key | Verify key fingerprints
- divergence: task results differ: ansible=[ok] krikri=[fatal]
- first differing line:

  ```
  ansible: ok: [localhost]
  krikri:  [ERROR]: Task failed: Action failed: The key downloaded from https://repo.zabbix.com/zabbix-official-repo.key holds primary keys with the fingerprints , only FBABD5FB20255ECAB22EE194D13D58E479EA5ED4, A1848F5352D022B9471D83D0082AB56BA14FE591, 4C3D6F2CC75F5146754FC374D913219AB5333005, 84162C39F000750DDAEB816305A7FAEC227618D8 are trusted, refusing to import it.
  ```

- round versions: krikri 0.9.3289, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is the captured ansible transcript of `playbook.yml`, which replays
the role's own "Collect key fingerprints" task before the extracted assertion
(that `set_fact` produced the empty list the assertion rejected). Its
`TASK [<role> : ...]` banners lost the role prefix because the case runs the tasks
as a plain play.

krikri's replay (`test/integration/divergence_corpus_test.cr`) compares a case's
whole transcript, and only real ansible may produce one
(`test/fixtures/divergence/README.md`). Capture it from this directory with the
checkout's capture tool (`bin/krikri-capture-case`, or its predecessor
`scripts/capture_divergence_case.sh`):

    bin/krikri-capture-case test/fixtures/divergence/2087-buluma-zabbix-repository-rpm-key-verify-key-fingerprints

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/buluma.zabbix_repository/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task bodies were lifted verbatim from `work/roles/buluma.zabbix_repository/tasks/rpm-key.yml`;
the role variables they reference are supplied in `playbook.yml` with the values the
round's gpg run produced, since `vars/main.yml` and the earlier gpg tasks are not
part of the extracted case.

## Divergent block

### ansible

```
TASK [rpm-key | Verify key fingerprints] ***************************************
ok: [localhost]

```

### krikri

```
TASK [rpm-key | Verify key fingerprints] ***************************************
[ERROR]: Task failed: Action failed: The key downloaded from https://repo.zabbix.com/zabbix-official-repo.key holds primary keys with the fingerprints , only FBABD5FB20255ECAB22EE194D13D58E479EA5ED4, A1848F5352D022B9471D83D0082AB56BA14FE591, 4C3D6F2CC75F5146754FC374D913219AB5333005, 84162C39F000750DDAEB816305A7FAEC227618D8 are trusted, refusing to import it.
Origin: <WORK>/roles/buluma.zabbix_repository/tasks/rpm-key.yml:57:7

55           | list }}
56
57     - name: rpm-key | Verify key fingerprints
         ^ column 7

fatal: [localhost]: FAILED! => {"assertion": "_zabbix_repository_rpm_key_found | length > 0", "changed": false, "evaluated_to": false, "msg": "The key downloaded from https://repo.zabbix.com/zabbix-official-repo.key holds primary keys with the fingerprints , only FBABD5FB20255ECAB22EE194D13D58E479EA5ED4, A1848F5352D022B9471D83D0082AB56BA14FE591, 4C3D6F2CC75F5146754FC374D913219AB5333005, 84162C39F000750DDAEB816305A7FAEC227618D8 are trusted, refusing to import it."}

```
