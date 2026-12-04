# uspdev.vimspell: Download languages

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2319
- role: uspdev.vimspell
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796375226/uspdev_vimspell
- phase: cold (block 5)
- task: Download languages
- divergence: bytes differ (1228 B ansible, 1280 B krikri)
- first differing line:

  ```
  ansible: [ERROR]: Task failed: Module failed: Connection failure: Remote end closed connection without response
  krikri:  [ERROR]: Task failed: Module failed: <NETWORK_ERROR>
  ```

- round versions: krikri 0.9.3448, ansible-playbook [core 2.21.6]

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

    bin/krikri-capture-case test/fixtures/divergence/2319-uspdev-vimspell-download-languages

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/uspdev.vimspell/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/uspdev.vimspell/tasks/download.yml:9`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Download languages] ******************************************************
[ERROR]: Task failed: Module failed: Connection failure: Remote end closed connection without response
Origin: <WORK>/roles/uspdev.vimspell/tasks/download.yml:9:3

7     group: "{{ vimspell_user }}"
8
9 - name: Download languages
    ^ column 3

failed: [localhost] (item=en) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/en.utf-8.spl", "elapsed": "<TIME>", "item": "en", "msg": "Connection failure: Remote end closed connection without response", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/en.utf-8.spl"}
failed: [localhost] (item=es) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/es.utf-8.spl", "elapsed": "<TIME>", "item": "es", "msg": "Connection failure: Remote end closed connection without response", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/es.utf-8.spl"}
failed: [localhost] (item=pt) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/pt.utf-8.spl", "elapsed": "<TIME>", "item": "pt", "msg": "Connection failure: Remote end closed connection without response", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/pt.utf-8.spl"}

```

### krikri

```
TASK [Download languages] ******************************************************
[ERROR]: Task failed: Module failed: <NETWORK_ERROR>
Origin: <WORK>/roles/uspdev.vimspell/tasks/download.yml:9:3

7     group: "{{ vimspell_user }}"
8
9 - name: Download languages
    ^ column 3

failed: [localhost] (item=pt) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/pt.utf-8.spl", "elapsed": "<TIME>", "item": "pt", "msg": "<NETWORK_ERROR>", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/pt.utf-8.spl"}
[ERROR]: Task failed: Module failed: <NETWORK_ERROR>): Connection reset by peer>
Origin: <WORK>/roles/uspdev.vimspell/tasks/download.yml:9:3

7     group: "{{ vimspell_user }}"
8
9 - name: Download languages
    ^ column 3

failed: [localhost] (item=en) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/en.utf-8.spl", "elapsed": "<TIME>", "item": "en", "msg": "<NETWORK_ERROR>): Connection reset by peer>", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/en.utf-8.spl"}
failed: [localhost] (item=es) => {"ansible_loop_var": "item", "changed": false, "dest": "/root/.vim/spell/es.utf-8.spl", "elapsed": "<TIME>", "item": "es", "msg": "<NETWORK_ERROR>", "url": "https://ftp.pl.vim.org/pub/vim/runtime/spell/es.utf-8.spl"}

```
