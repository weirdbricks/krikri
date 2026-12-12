# #2555 - a check-mode directory copy must not write, and directory_mode covers every created directory

- Issue: https://github.com/weirdbricks/krikri/issues/2555
- Module: `ansible.builtin.copy`
- Class: behaviour (check mode mutated the target) + file-attribute state

## What diverged

1. `--check` on a recursive `src:` copy created the whole destination tree
   (`dest_tree`, `dest_tree/src_tree`, `dest_tree/src_tree/sub` and the
   files). Real's action returns `changed: true` per file before any
   transfer and runs the per-directory file module in its compare-only
   check-mode branch, so nothing is created; the stat task printed
   `dest_tree exists after --check: False` for real and `True` for krikri.
2. With `directory_mode: '0700'` and `src: src_tree` (no trailing "/"),
   real creates `dest_tree` AND `dest_tree/src_tree` from copy.py's
   `dest.endswith(os.sep)` makedirs call and applies directory_mode to
   every directory it created (adjust_recursive_directory_permissions).
   krikri's plain `mkdir_p` left the created `dest_tree` at the umask
   default (0775 under the test umask, 0755 on a normal host).

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
