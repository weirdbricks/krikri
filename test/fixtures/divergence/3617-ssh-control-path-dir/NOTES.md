# #3617 - ansible_control_path_dir ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: ssh control-path handling

**What diverged.** `ansible_control_path_dir` (and its env/ini layers)
moves ssh's ControlPath directory; real formats
`ControlPath="<dir>/<sha1(host-port-user)[:10]>"` and creates the
directory 0700. krikri hard-coded `~/.ansible/cp`. The stub prints the
ControlPath argv.
