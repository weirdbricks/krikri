# dev-sec.ssh-hardening: create sshd_config and set permissions to root/600

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #1997
- role: dev-sec.ssh-hardening
- round dir: /home/labros/git_work/krikri-role-tester/logs___1795906053/dev-sec_ssh-hardening
- phase: cold (block 26)
- task: create sshd_config and set permissions to root/600
- divergence: bytes differ (788 B ansible, 1503 B krikri)
- first differing line:

  ```
  ansible: Origin: <WORK>/roles/dev-sec.ssh-hardening/templates/opensshd.conf.j2
  krikri:  Origin: <WORK>/roles/dev-sec.ssh-hardening/tasks/hardening.yml:55:9
  ```

- round versions: krikri 0.9.3243, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/1997-dev-sec-ssh-hardening-create-sshd-config-and-set-permissions-to-root-600

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/dev-sec.ssh-hardening/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/dev-sec.ssh-hardening/tasks/hardening.yml:46`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [create sshd_config and set permissions to root/600] **********************
[ERROR]: Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>

Task failed.
Origin: <WORK>/roles/dev-sec.ssh-hardening/tasks/hardening.yml:46:3

44   when: ssh_server_hardening | bool
45
46 - name: create sshd_config and set permissions to root/600
     ^ column 3

<<< caused by >>>

Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>
Origin: <WORK>/roles/dev-sec.ssh-hardening/templates/opensshd.conf.j2

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>"}

```

### krikri

```
TASK [create sshd_config and set permissions to root/600] **********************
[ERROR]: Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>

Task failed.
Origin: <WORK>/roles/dev-sec.ssh-hardening/tasks/hardening.yml:46:3

44   when: ssh_server_hardening | bool
45
46 - name: create sshd_config and set permissions to root/600
     ^ column 3

<<< caused by >>>

Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>
Origin: <WORK>/roles/dev-sec.ssh-hardening/tasks/hardening.yml:55:9

53     validate: '{{ sshd_path }} -T -C user=root -C host=localhost -C addr=localhost -C lport=22 -f %s'
54   notify: restart sshd
55   when: ssh_server_hardening | bool
           ^ column 9

[ERROR]: Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>

Task failed.
Origin: <WORK>/roles/dev-sec.ssh-hardening/tasks/hardening.yml:46:3

44   when: ssh_server_hardening | bool
45
46 - name: create sshd_config and set permissions to root/600
     ^ column 3

<<< caused by >>>

Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>
Origin: <WORK>/roles/dev-sec.ssh-hardening/templates/opensshd.conf.j2

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>"}

```
