# 3867 - unreachable task register omits exception/failed and leaks stderr

- Issue: https://github.com/weirdbricks/krikri/issues/3867
- Source: audit sweep of src/krikri/plugin_manager.cr
- Class: tier-1 behaviour (registered unreachable result shape)

An ssh task to a closed port with `register:` + `ignore_unreachable:` books an
unreachable result that `debug: var=r` reads back. Real ansible-core 2.21.6
registers the UnifiedTaskResult shape:

    changed: false, exception: "(traceback unavailable)", failed: false,
    msg: "Task failed: Failed to connect to the host via ssh: ...", unreachable: true

krikri's shared unreachable-result builder emitted only
`{changed, msg, stderr, unreachable}`: the controller's `exception` placeholder
was missing (the backfill only runs for truthy `failed`), and the transport
stderr leaked under `stderr`/`stderr_lines`, keys ansible never emits for an
unreachable result. The builder now emits the real registered shape and keeps
the transport detail on a private `_ansible_` key stripped before export.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`env.txt` drops this box's CryptographyDeprecationWarning
capture noise).
