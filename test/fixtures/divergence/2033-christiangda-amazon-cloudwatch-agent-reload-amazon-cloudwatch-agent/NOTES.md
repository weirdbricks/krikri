# christiangda.amazon_cloudwatch_agent: Reload amazon-cloudwatch-agent

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2033
- role: christiangda.amazon_cloudwatch_agent
- round dir: /home/labros/git_work/krikri-role-tester/logs___1795945091/christiangda_amazon_cloudwatch_agent
- phase: cold (block 30)
- task: Reload amazon-cloudwatch-agent
- divergence: bytes differ (1207 B ansible, 1207 B krikri)
- first differing line:

  ```
  ansible: fatal: [localhost]: FAILED! => {"changed": true, "cmd": ["/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl", "-a", "fetch-config", "-m", "ec2", "-c", "file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json", "-s"], "delta": "<TIME>", "end": "<TIME>", "msg": "The command exited with a non-zero return code.", "rc": 1, "start": "<TIME>", "stderr": "2026/11/29 04:41:34 ...
  krikri:  fatal: [localhost]: FAILED! => {"changed": true, "cmd": ["/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl", "-a", "fetch-config", "-m", "ec2", "-c", "file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json", "-s"], "delta": "<TIME>", "end": "<TIME>", "msg": "The command exited with a non-zero return code.", "rc": 1, "start": "<TIME>", "stderr": "2026/11/29 04:41:33 ...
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

    bin/krikri-capture-case test/fixtures/divergence/2033-christiangda-amazon-cloudwatch-agent-reload-amazon-cloudwatch-agent

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/christiangda.amazon_cloudwatch_agent/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/christiangda.amazon_cloudwatch_agent/handlers/main.yml:2`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
RUNNING HANDLER [Reload amazon-cloudwatch-agent] *******************************
[ERROR]: Task failed: Module failed: The command exited with a non-zero return code.
Origin: <WORK>/roles/christiangda.amazon_cloudwatch_agent/handlers/main.yml:2:3

1 ---
2 - name: Reload {{ cwa_package }}
    ^ column 3

fatal: [localhost]: FAILED! => {"changed": true, "cmd": ["/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl", "-a", "fetch-config", "-m", "ec2", "-c", "file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json", "-s"], "delta": "<TIME>", "end": "<TIME>", "msg": "The command exited with a non-zero return code.", "rc": 1, "start": "<TIME>", "stderr": "2026/11/29 04:41:34 E! please check if you can access the metadata service. For example, on linux, run 'wget -q -O - http://169.254.169.254/latest/meta-data/instance-id && echo'", "stderr_lines": ["2026/11/29 04:41:34 E! please check if you can access the metadata service. For example, on linux, run 'wget -q -O - http://169.254.169.254/latest/meta-data/instance-id && echo'"], "stdout": "****** processing amazon-cloudwatch-agent ******", "stdout_lines": ["****** processing amazon-cloudwatch-agent ******"]}

```

### krikri

```
RUNNING HANDLER [Reload amazon-cloudwatch-agent] *******************************
[ERROR]: Task failed: Module failed: The command exited with a non-zero return code.
Origin: <WORK>/roles/christiangda.amazon_cloudwatch_agent/handlers/main.yml:2:3

1 ---
2 - name: Reload {{ cwa_package }}
    ^ column 3

fatal: [localhost]: FAILED! => {"changed": true, "cmd": ["/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl", "-a", "fetch-config", "-m", "ec2", "-c", "file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json", "-s"], "delta": "<TIME>", "end": "<TIME>", "msg": "The command exited with a non-zero return code.", "rc": 1, "start": "<TIME>", "stderr": "2026/11/29 04:41:33 E! please check if you can access the metadata service. For example, on linux, run 'wget -q -O - http://169.254.169.254/latest/meta-data/instance-id && echo'", "stderr_lines": ["2026/11/29 04:41:33 E! please check if you can access the metadata service. For example, on linux, run 'wget -q -O - http://169.254.169.254/latest/meta-data/instance-id && echo'"], "stdout": "****** processing amazon-cloudwatch-agent ******", "stdout_lines": ["****** processing amazon-cloudwatch-agent ******"]}

```

**Host independence (#2950).** `ansible_virtualization_type` is pinned by
`library/pin_virtualization_facts.py`; the case's `when:` excludes container
guests, and CI runs the suite in one. `expected.out` re-recorded.
