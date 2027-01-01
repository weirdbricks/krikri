# 3942 - command/shell EACCES chdir error

- Issue: https://github.com/weirdbricks/krikri/issues/3942
- Class: `ansible.builtin.command`/`shell` chdir failure result shape

Real command.py/shell.py perform the actual `os.chdir(chdir)` and wrap its
OSError as "Unable to change directory before execution." krikri gated on
`File.directory?` and a stat-only errno probe: an existing 000 directory
passed the check and reached spawn (command: "Error executing command."
rc 13) or the shell's `cd` (shell: changed true, rc 2), and a path beneath a
non-searchable ancestor made `File.directory?` raise a plugin execution
error. The chdir check now uses the same stat + X_OK lookup the kernel
performs for os.chdir, so both cases report `[Errno 13] Permission denied`
in the generic chdir failure shape.

The setup tasks file-chmod the directory to 0000, so the case works from a
plain git checkout (git keeps no 000 directory modes). The case needs a
non-root user: root searches any directory regardless of its mode. CI runs
as uid 1000.

`expected.out` was captured from ansible-core 2.21.6, never from krikri.
