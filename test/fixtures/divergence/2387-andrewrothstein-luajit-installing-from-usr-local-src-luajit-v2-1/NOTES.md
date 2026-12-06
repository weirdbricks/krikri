# andrewrothstein.luajit: Installing from /usr/local/src/LuaJIT-v2.1...

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2387
- role: andrewrothstein.luajit
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796521117/andrewrothstein_luajit
- phase: cold (block 18)
- task: Installing from /usr/local/src/LuaJIT-v2.1...
- divergence: task results differ: ansible=[changed] krikri=[fatal]
- first differing line:

  ```
  ansible: changed: [localhost]
  krikri:  [ERROR]: Task failed: Finalization of task args for 'ansible.builtin.command' failed: Error while resolving value for 'creates': 'luajit_relver' is undefined
  ```

- round versions: krikri 0.9.3508, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/2387-andrewrothstein-luajit-installing-from-usr-local-src-luajit-v2-1

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/andrewrothstein.luajit/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/andrewrothstein.luajit/tasks/main.yml:36`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Installing from /usr/local/src/LuaJIT-v2.1...] ***************************
changed: [localhost]

```

### krikri

```
TASK [Installing from /usr/local/src/LuaJIT-v2.1...] ***************************
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.command' failed: Error while resolving value for 'creates': 'luajit_relver' is undefined

Task failed.
Origin: <WORK>/roles/andrewrothstein.luajit/tasks/main.yml:36:3

34     src: '{{ luajit_relver_txt }}'
35   register: luajit_relver
36 - name: Installing from {{ luajit_src_root_dir }}...
     ^ column 3

<<< caused by >>>

Finalization of task args for 'ansible.builtin.command' failed.
Origin: <WORK>/roles/andrewrothstein.luajit/tasks/main.yml:39:3

37   become: '{{ luajit_escalate }}'
38   become_user: root
39   ansible.builtin.command: make install
     ^ column 3

<<< caused by >>>

Error while resolving value for 'creates'.
Origin: <WORK>/roles/andrewrothstein.luajit/tasks/main.yml:42:14

40   args:
41     chdir: '{{ luajit_src_root_dir }}'
42     creates: '{{ luajit_target_exe }}'
                ^ column 14

<<< caused by >>>

'luajit_relver' is undefined
Origin: <WORK>/roles/andrewrothstein.luajit/vars/main.yml:6:20

4 luajit_src_root_dir: '{{ luajit_parent_srcs_dir }}/LuaJIT-{{ luajit_branch }}'
5 luajit_relver_txt: '{{ luajit_src_root_dir }}/src/luajit_relver.txt'
6 luajit_target_exe: /usr/local/bin/luajit-{{ luajit_ver }}.{{ luajit_relver.content | b64decode | trim }}
                     ^ column 20

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Finalization of task args for 'ansible.builtin.command' failed: Error while resolving value for 'creates': 'luajit_relver' is undefined"}

```
