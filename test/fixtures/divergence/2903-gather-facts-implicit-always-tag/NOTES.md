# 2903 - Gathering Facts lacks its implicit 'always' tag under --tags

- Issue: https://github.com/weirdbricks/krikri/issues/2903
- Playbook: the issue's repro verbatim (`gather_facts: true`, one debug task
  tagged `one`), run with `--tags other`.

## What diverged

ansible-playbook's play iterator builds the implicit "Gathering Facts" as a
real synthetic task: `tags: ['always']` when the play declares no tags of its
own, and the play's tags otherwise (`executor/play_iterator.py:157-159`). That
task then goes through the same `evaluate_tags` selection as any play task, so
`--tags other` on an untagged play still gathers facts, and `--skip-tags
always` drops the gather while the play's own tagged tasks run.

krikri gathered facts from a plain boolean that no tag filter ever consulted:
under `--tags other` the fact task vanished (the play printed only its PLAY
banner and an empty recap, losing the host line), and under `--skip-tags
always` it gathered anyway. Pinning `--tags other` here makes the missing
Gathering Facts task and recap line the whole difference.

The same fix also made a bare `--skip-tags all` keep `always`-tagged tasks,
matching real's `if 'always' not in tags or 'always' in skip_tags`.

## What this case pins

Real ansible-core 2.21.6's full transcript: the PLAY banner, the
`TASK [Gathering Facts]` banner with `ok: [testhost]`, and the recap line with
`ok=1` - output krikri printed none of before the fix. The inventory pins the
interpreter so no discovery warning enters the transcript, and `flags.txt`
carries the failing `--tags other` invocation. `expected.out` is real
ansible-playbook 2.21.6's, via `bin/krikri-capture-case`.
