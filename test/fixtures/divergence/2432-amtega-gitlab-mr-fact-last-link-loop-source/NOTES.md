# 2432 - amtega.gitlab_mr_fact

Issue: https://github.com/weirdbricks/krikri/issues/2432
Role: `amtega.gitlab_mr_fact` (rocky, round `logs___1796634152`)

## What diverged

In check mode the role's `Load merge requests info` task
(`tasks/main.yml:23`) failed real ansible with `object of type 'dict' has
no attribute 'link'`; krikri skipped the task (`skipping: [testhost]`), ran
the following `set_fact` and exited 0. Everything else matched.

## Cause

The `uri` task that fills `gitlab_mr_fact_get_pages_result` has no
check-mode support, so a `--check` run skips it and the registered result
is a dict without a `link` key. The failing task's `loop:` source is
`{{ range(gitlab_mr_fact_total_pages | int) | list }}`, where
`gitlab_mr_fact_total_pages` is a block `vars:` value
(`{{ gitlab_mr_fact_last_link | regex_replace(...) }}`) whose own value
reads `gitlab_mr_fact_get_pages_result.link`.

ansible-core renders those stored values strictly at the use site that
reads them, so the miss fails the loop source. krikri's strict-undefined
probe re-resolved the loop source's names LENIENTLY (the eval that read
`total_pages` fabricated an empty string out of the miss and
`regex_replace` returned it), so the probe saw a clean evaluation and the
loop resolved to zero items.

`Krikri.consumed_miss_message` - the one shared "did this expression
consume a missing attribute" decision every strict-undefined emitter asks
- now enters a strict span around its probe, so a nested templated value
re-rendered while the probe resolves it inherits the strictness every
other strict span had.

The failure's `caused by` Origin then names the wrong definition: both
`gitlab_mr_fact_total_pages` and `gitlab_mr_fact_last_link` render to the
same message, and the definition scan's exactly-one-match rule gave up and
fell back to the loop keyword's value token. Real names the INNERMOST
definition (the value whose own render raised), so the scan now drops a
candidate whose own value reads another failing candidate.

Both halves were verified in check mode against ansible-core 2.21.6.

## Fixture

`playbook.yml` is the role's `tasks/main.yml` copied verbatim inside a
play, with the role's defaults and `vars/main.yml` entries pinned inline.
`--check` (in `flags.txt`) is what makes the `uri` task skip, so the case
can only be replayed in check mode; the skipped task means the case needs
no network and no real host.
