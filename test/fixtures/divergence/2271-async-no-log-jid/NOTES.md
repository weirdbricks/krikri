# 2271 - buluma.owncloud

- Issue: https://github.com/weirdbricks/krikri/issues/2271
- Role: `buluma.owncloud` (ubuntu), round round29938251, cold and warm phases
- Task: `buluma.owncloud : Initialize oCIS configuration`

## What diverged

The role's `ocis init` task runs `async: 120, poll: 5` with `no_log: true`.
Real ansible prints `ASYNC OK on testhost: jid=None` for it; krikri printed the
real job id.

The line comes from the default callback's `v2_runner_on_async_ok`, which reads
`result.result.get('ansible_job_id')`. For a `no_log` task ansible's
`as_result_dict(for_callback=True, censor_callback_result=True)` keeps only its
`PRESERVE` set (`_ansible_no_log`, `attempts`, `changed`, `deprecations`,
`exception`, `retries`, `warnings`) plus the `censored` message, so the exported
callback result carries no `ansible_job_id` and the callback prints `None`. The
same holds for `ASYNC FAILED` (`v2_runner_on_async_failed`). `ASYNC POLL` lines
keep the real jid, because they are sent with the synthetic `async_status` task
whose own `no_log` is False.

## What this case pins

The role's task with only the command swapped for a `sleep`, so it runs
in-process, plus a second, failing no_log async job for the `ASYNC FAILED`
half. Both callback lines print `jid=None`, and the transcript is what real
ansible-core 2.21.6 prints (`expected.out`, captured with
`bin/krikri-capture-case`).

`env.txt` pins `ANSIBLE_ASYNC_DIR` absolutely: the harness points `HOME` at the
case's scratch tree, while real ansible resolves the `async_status` side's `~`
from `/etc/passwd` and `async_wrapper` expands the module's own `$HOME`, so a
`~`-derived async dir would make the poll miss the job file ("could not find
job"). An absolute dir is the one spelling both sides, and both engines, agree
on.

The jobs finish inside the first poll tick, so no `ASYNC POLL` line appears in
the recording: those lines name a live jid, which no replay could reproduce.
