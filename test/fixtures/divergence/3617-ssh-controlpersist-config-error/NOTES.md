# #3617 - ssh rejecting ControlPersist is a FAILED controller error

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: transport error wording/result shape

**What diverged.** ansible-core's ssh.py maps a nonzero exit whose stderr
says `Bad configuration option: ControlPersist` or `unknown configuration
option: ControlPersist` to a controller-side `AnsibleError` telling the
user to set `ANSIBLE_SSH_ARGS=""` (or `ssh_args` in the config file),
failing the task (exit 2). krikri booked the 255 UNREACHABLE.
