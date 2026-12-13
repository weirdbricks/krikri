# bertvv.bind: Main BIND config file

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2032
- role: bertvv.bind
- round dir: /home/labros/git_work/krikri-role-tester/logs___1795945091/bertvv_bind
- phase: cold (block 24)
- task: Main BIND config file
- divergence: bytes differ (614 B ansible, 809 B krikri)
- first differing line:

  ```
  ansible: [ERROR]: Task failed: Module failed: failed to validate
  krikri:  [ERROR]: Task failed: Syntax error in template: No filter named 'ipaddr'.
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

    bin/krikri-capture-case test/fixtures/divergence/2032-bertvv-bind-main-bind-config-file

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/bertvv.bind/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/bertvv.bind/tasks/main.yml:99`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Main BIND config file] ***************************************************
[ERROR]: Task failed: Module failed: failed to validate
Origin: <WORK>/roles/bertvv.bind/tasks/main.yml:99:3

97   tags: bind
98
99 - name: Main BIND config file
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "checksum": "bbea544dfef6012ff6e4299d86a05ea45609c022", "exit_status": 1, "msg": "failed to validate", "stderr": "", "stderr_lines": [], "stdout": "/root/.ansible/tmp/<TMP> option 'dnssec-enable' no longer exists\n", "stdout_lines": ["/root/.ansible/tmp/<TMP> option 'dnssec-enable' no longer exists"]}

```

### krikri

```
TASK [Main BIND config file] ***************************************************
[ERROR]: Task failed: Syntax error in template: No filter named 'ipaddr'.

Task failed.
Origin: <WORK>/roles/bertvv.bind/tasks/main.yml:99:3

97   tags: bind
98
99 - name: Main BIND config file
     ^ column 3

<<< caused by >>>

Syntax error in template: No filter named 'ipaddr'.
Origin: <WORK>/roles/bertvv.bind/templates/etc_named.conf.j2:183

181 {% for network in bind_zone.ipv6_networks %}
182
183 zone "{{ (network | ipaddr('revdns'))[-(9+(network|regex_replace('^.*/','')|int)//2):] }}" IN {
    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Syntax error in template: No filter named 'ipaddr'."}

```
