# #2398 - Primexz.sp_utm_node_exporter: `file` diverges when the path's parent is a file

- Issue: https://github.com/weirdbricks/krikri/issues/2398
- Role: `Primexz.sp_utm_node_exporter` (ubuntu host, round `round29942368`)
- Class: output gap - the failure text (and, for the second task, which task
  fails at all) differs from real ansible's

**What diverged.** The role's own "Extract node exporter binary" task runs
`tar -xf <tarball> node_exporter-<ver>.linux-amd64/node_exporter -C
{{ node_exporter_home_dir }} --strip-components=1`, and on both hosts it
left the binary sitting AT `/root/node_exporter` rather than inside it. Two
later tasks then ran against that shape:

- `Set permissions on node exporter binary` (tasks/main.yml:80,
  `file: path={{ node_exporter_home_dir }}/node_exporter mode=0755`) - the
  path's parent component is a regular file. Real ansible's `get_state()`
  wraps only its `os.lstat` and catches `FileNotFoundError`/`PermissionError`,
  so the `ENOTDIR` it raises escapes uncaught and the module crashes:

  ```
  [ERROR]: Task failed: Module failed: [Errno 20] Not a directory: b'/root/node_exporter/node_exporter'
  fatal: [testhost]: FAILED! => {"changed": false, "msg": "Task failed: Module failed: [Errno 20] Not a directory: b'/root/node_exporter/node_exporter'"}
  ```

  krikri probed the path leniently, saw it as absent, and answered
  `ensure_file`'s `"file (...) is absent, cannot continue"` with a
  `path`/`state` block - a normal `fail_json`, not a crash.

- `Create node exporter directories` (tasks/main.yml:50, `file: path={{ ... }}
  state=directory mode=0755 force=true`) - the WARM run, where the binary is
  already there. Real `ensure_directory`'s `elif prev_state != 'directory'`
  branch fails with `"<path> already exists as a file"` plus the path's stat
  block; krikri reached its component mkdir and leaked Crystal's own
  `"Unable to create directory: '<path>': File exists"`.

**Fix.** `plugins/file.cr`'s `execute` now asks `stat_crash_result` first,
which mirrors `get_state()`'s catch list (ENOENT absent, EACCES the
warn-as-absent pair, every other errno an uncaught exception routed through
`PluginResult.module_crash`), and `handle_directory` fails a
`prev_state != 'directory'` path with real's message after resolving a
followed symlink the way `ensure_directory` does.

**Why the play is only these tasks.** Both are the role's own YAML with the
role's defaults as play vars (`become: yes` dropped, the case runs on
localhost as the invoking user). Downloading and untarring the real release
is a network+host mutation the case does not need: `copy:` stages exactly
the file the role's extract task had left behind, which is the whole
trigger.
