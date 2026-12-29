# #3617 - ansible_ssh_args variable and ssh/common/extra option layers

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: ssh option precedence

**What diverged.** `ansible_ssh_args` replaces the default `ssh_args`
(`-C -o ControlMaster=auto -o ControlPersist=60s`), and
`ansible_ssh_common_args`/`ansible_ssh_extra_args` place options in that
order. krikri ignored `ansible_ssh_args` entirely and kept the default
ControlPersist options, changing both the argv and whether a ControlPath
is added. The stub prints the marker/control options it sees.
