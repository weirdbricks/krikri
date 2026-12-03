# jtyr.yumrepo: an extra `skipped_reason` deprecation for a `when:` operand

- issue: #2264
- role: jtyr.yumrepo (rocky, master)
- round: round29938126 (krikri 0.9.3414, commit 28daaf04209d)
- phase: cold and warm (same block both times)
- task: `Clean yum cache` (`tasks/main.yaml:115`, `when: repo_file and
  repo_file.changed`)
- divergence: `repo_file` is the aggregate a zero-item `with_dict` loop
  registers, which ansible-core 2.21 tags with the deprecated
  `skipped_reason` leaf. krikri printed a `[DEPRECATION WARNING]: The
  'skipped_reason' value is deprecated.` block anchored at that `when:` line;
  real printed nothing, so the cold transcript carried ten extra lines:

  ```
  [DEPRECATION WARNING]: The 'skipped_reason' value is deprecated. This feature will be removed from ansible-core version 2.24.
  Origin: <WORK>/roles/jtyr.yumrepo/tasks/main.yaml:115:9

  113   shell: yum clean all
  114   changed_when: False
  115   when: repo_file and repo_file.changed
              ^ column 9

  Use 'skip_reason' instead.
  ```

  A condition is ONE templating operation in real, so only its own RESULT is
  finalized - which is what reveals a tagged leaf - never an operand
  evaluated on the way there. `when: repo_file` and `when: repo_file or
  false` do warn (the aggregate IS the result, live-verified against
  2.21.6), while `when: repo_file and repo_file.changed` and `when: not
  repo_file` warn not at all. krikri evaluated the `and` operand through a
  structured evaluation of its own and reported the container it returned.
- round versions: krikri 0.9.3414, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

The case carries the role's first two tasks verbatim plus its handler, with
the role's own `yumrepo_repos: {}` default as a play var (this directory
ships no role tree). Both tasks are skipped - the loop has no items and the
`when:` answers False - so nothing on the host is touched and the whole
transcript is the two skips and the recap. The `Clean yum cache` task's
`shell: yum clean all` never runs, which is also why the case needs no
`flags.txt`.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2264-jtyr-yumrepo-conditional-operand-skipped-reason
