# #3616 - implicit localhost ansible_host and inventory_file/dir

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: implicit localhost inventory synthesis

**What diverged.** Krikri's synthesized implicit localhost had no
`ansible_host` (so magic vars fell back to `localhost`) and the vars-side
path magic vars fell back to the run's `-i` source, exposing
`inventory_file`/`inventory_dir` that real leaves undefined on implicit
localhost. Real reports `ansible_host=127.0.0.1`, `ansible_connection=local`,
and neither inventory path variable defined even when `-i` is used. The
inventory-side synthesized Host now carries `ansible_host=127.0.0.1` and no
inventory source; the vars-side hiding of inventory_file/dir for implicit
localhost is owned by the vars_context/magic_vars/host_views agent.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
