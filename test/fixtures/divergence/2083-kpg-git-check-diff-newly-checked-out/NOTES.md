# 2083 - git: a check-mode clone's diff names the commit it would check out

- Issue: https://github.com/weirdbricks/krikri/issues/2083
- Role: none - kpg playbook `000003-multi-hostname-happy`, play #3.1's
  `Git #3.1` task
- Evidence: the issue body's captured transcript (that round's directory is
  gone; this case is the issue's own task)

## What diverged

ansible-core's git module builds a `diff` payload itself and hands it back
under `prepared` (`git.py:get_diff`), which Ansible's default callback prints
verbatim between the task banner and the status line. With `--diff`, a clone
whose destination has no repository yet has `before=None`, so the payload is
just the commit it would check out:

    TASK [Git #3.1] ***
    >> Newly checked out 36de60ce71385c1e0d550dd2afc7a052701fc4ca
    changed: [target -> target2]

krikri's git plugin reported the same `changed`/`before`/`after` result but
never built a diff, so that line was missing.

Live-verified against ansible-core 2.21.6 on a local fixture repo: the line
prints in both check and real mode, and only under `--diff`. The other
`get_diff` shapes are `git diff <before> <after>` output on an update (git.py
fetches the target commit first, in check mode too), `>> No visual
differences between <before> and <after>`, and the
`>> Failed to get proper diff between ...` fallbacks; an unchanged pair
returns no diff at all.

## Case

- The issue's task verbatim except for what cannot run in the corpus:
  `delegate_to`/`delegate_facts` dropped (the case runs on localhost), the
  `when: kpg_task_0 is succeeded` guard dropped (the hostname task that
  registered it is not part of this case; the issue's diff shows it
  succeeding), and the destination moved into the case's own tree.
- The generator image's `/opt/kpg-fixtures/repo.git` is rebuilt by a
  `check_mode: false` setup task with pinned commit metadata, so the HEAD sha
  the prepared line names is identical on every capture and replay.
- `flags.txt` carries `--check` and `--diff`, the round's invocation.
- `expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
  2.21.6.
