# #2414 - ikke_t.grafana_podman: a failed no_log task's [ERROR] block is missing

- Issue: https://github.com/weirdbricks/krikri/issues/2414
- Role: `ikke_t.grafana_podman` (round `logs___1796556913/ikke_t_grafana_podman`,
  ubuntu) via its dependency `ikke_t.podman_container_systemd`, task
  `roles/ikke_t.podman_container_systemd/tasks/main.yml:112` "running single
  container, ensure we have up to date container image"
- Class: behaviour / structured output - the `[ERROR]: Task failed:` block and
  its Origin block are missing above the censored fatal line
- Split off: #2409 (the `Convert container_image_list` truthiness bug) fixed
  the earlier tasks; this role still diverged at the pull itself

**What diverged.** Real ansible prints, for the failed `no_log: true` pull:

```
[ERROR]: Task failed: Module failed: Failed to pull image grafana/grafana:latest
Origin: <WORK>/roles/ikke_t.podman_container_systemd/tasks/main.yml:112:5
...
failed: [testhost] (item=(censored due to no_log)) => {"censored": "...", "changed": false}
```

krikri printed the censored fatal line only, with no block above it.

**Why krikri had it wrong.** `ResultDisplay` gated the `[ERROR]: Task failed:`
block for a no_log task behind a per-message whitelist
(`no_log_error_block_allowed?`): only messages that whitelist deemed incapable
of carrying a secret got their block. podman_image's
`Failed to pull image <ref>` echoes the task's image name, so it was not on the
list. Real ansible's `no_log` censors the RESULT dump, never the error summary,
which is built from the raw message and printed for every failed task
(live-verified vs 2.21.6, including a no_log `fail:` whose block prints a
rendered secret in full).

**Fix.** `ResultDisplay#emit_task_error_block` prints the block for every
failed task; the whitelist and its three call sites' gate are gone. This is the
one rule every `Module failed:` / `Action failed:` message now follows.

**Fixture.** The role's task is copied verbatim (only the play, the role's own
`container_run_as_user` default and the appellee's `_container_image_list` are
supplied, and `become`/`become_user` are dropped since the case runs as a
normal user on localhost). The tag `krikri-2414-no-such-tag` cannot exist, so
the pull fails everywhere instead of depending on a registry. `env.txt` points
`ANSIBLE_COLLECTIONS_PATH` at the case's own `envcoll` tree, which ships
containers.podman 1.17.0's `podman_image` and `module_utils` - the release
`plugins/podman_image.cr` is ported from and the one every round installs.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with that tree in place.
