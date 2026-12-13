# #2254 - kpg group_by: get_url's backup name and the dest mode it leaves

- Issue: https://github.com/weirdbricks/krikri/issues/2254
- Source: `krikri-playbook-generator` playbook `000003-multi-group_by-happy`
  (seed 1796255565), "Get_url #3.1"

**What diverged.** The engines printed the same output but left the reference
hosts in different states, in two ways, both in `get_url`'s final write:

1. The timestamped backup was named `dest-0400.txt.<TIMESTAMP>~` where real
   names it `dest-0400.txt.<PID>.<TIMESTAMP>~` (`backup_local`'s
   `<path>.<pid>.<YYYY-MM-DD@HH:MM:SS>~`, the pid being the fresh module
   process). The kpg state diff masks the digits, so the missing pid segment
   showed up as an extra/absent state entry.
2. Re-fetching onto the fixture's pre-seeded destination turned its mode from
   `0400` into `0644`. `get_url` calls `atomic_move` without `keep_dest_attrs`,
   so its default applies: an existing dest's owner and mode are carried onto
   the staged download (`os.chown` + `shutil.copystat`) before the rename. The
   kpg task stages under `tmp_dest: /tmp/kpg-work/dir-0600`, i.e. on dest's own
   filesystem, so the final move is that rename - and krikri landed the staging
   temp's own `0666 & ~umask` instead.

**Fixture.** The playbook's `get_url` task with the parameters that matter to
the divergence (`backup`, `dest`, `force`, `tmp_dest`, and the same-second
`timeout`) and these adaptations:

- `url:` is a local `file://` source instead of the generator's fixture HTTP
  server, so the case needs no live service; `decompress` drops out with it.
- `owner:`/`group:`/`url_username:`/`force_basic_auth:` and the task-level
  proxy `environment:` are dropped: the generator ran as root in its podman
  template, and none of them touches the write path under test.
- the destination is seeded with mode `0640` instead of the fixture set's
  `0400`: an unprivileged replay cannot write a `0400` file, and `0400` vs
  `0640` exercises the same "existing dest keeps its mode" behaviour.

The mode is read back through the registered result's own `mode:` key, which
both engines fill from the destination's post-write stat; the backup's name
carries a pid and a timestamp, so it is pinned by the spec in
`test/integration/get_url_test.cr` instead of by this transcript.
