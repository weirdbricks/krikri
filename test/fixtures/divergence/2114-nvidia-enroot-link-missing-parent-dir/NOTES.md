Issue: https://github.com/weirdbricks/krikri/issues/2114

Role: nvidia.enroot (ubuntu), round 1796067942, cold and warm.

The role's `install bash completions` task links /usr/share/enroot/bash_completion
into /etc/bash_completion.d/enroot.bash_completion without creating that
directory first, so the link syscall dies on ENOENT. Real file.py wraps the
OSError as fail_json(msg=f"Error while linking: {to_native(e)}", path=path),
which prints both names in Python's bytes repr (src -> dest) and carries no
stderr key; krikri reported a fixed "Failed to create symbolic link" plus the
Crystal exception text under stderr.

Capture notes: the case uses the playbook itself as the link's src (it exists,
like enroot's bash_completion does) and a dest whose parent directory is never
created - the same ENOENT ansible hit inside the role. Both absolute paths run
under the scratch copy, so they normalize to <WORK>.
