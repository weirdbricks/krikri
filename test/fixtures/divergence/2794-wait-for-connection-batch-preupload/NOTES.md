# #2794 - wait_for_connection cannot wait when later tasks exist

- Issue: https://github.com/weirdbricks/krikri/issues/2794

**What diverged.** The up-front batch plugin upload
(`PluginManager.batch_upload_plugins_for_playbook`) pre-uploads every task's
module to every host before any task runs. It already skipped
`wait_for_connection:` itself, but still collected the modules of the tasks
that follow it, so the eager SSH upload connected to the not-yet-reachable
host and booked it UNREACHABLE before the wait could run. krikri failed in 0s;
ansible-core transfers modules lazily per task, so it retried until
`timeout:` and failed with "timed out waiting for ping module test" after
8 elapsed seconds.

**Fixture.** The issue's play verbatim (`wait_for_connection: timeout: 8`
followed by `setup:`, `gather_facts: false`) against 127.0.0.1:2, whose
refused port stands in for a freshly created server still booting.
`expected.out` is real ansible-core 2.21.6.

**Fix.** Plugin collection now stops at a connection-wait barrier
(`wait_for_connection:` and `reboot:`, nested blocks included): everything
after one uploads lazily on first dispatch (`ensure_uploaded`), as ansible
does.
