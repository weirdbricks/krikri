# #3617 - ansible_control_path ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: ssh control-path handling

**What diverged.** `ansible_control_path` (and env/ini
`control_path`) supplies the full ControlPath value (with
`%(directory)s` formatting); krikri always hashed into
`~/.ansible/cp`. The stub prints the ControlPath argv.
