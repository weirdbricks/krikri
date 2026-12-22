# #3188 - vandycknick.dotfiles clone fails over ssh without BatchMode=yes

- Issue: https://github.com/weirdbricks/krikri/issues/3188
- Role: `vandycknick.dotfiles` (rocky)
- Module: `ansible.builtin.git`
- Class: output gap (extra `ssh_askpass` stderr line)

## What diverged

The role's "Clone dotfiles repo locally." task leaves `accept_hostkey` false
and sets no `ssh_opts:`, so ansible's `set_git_ssh_env()` still emits
`GIT_SSH_COMMAND='ssh -o BatchMode=yes'` and ssh never attempts askpass.
Krikri only built that export when an ssh option was present, so OpenSSH ran
`ssh-askpass` on the failed host-key lookup and added
`ssh_askpass: exec(/usr/bin/ssh-askpass): No such file or directory` to the
module's msg and stderr.

`bin/ssh` stands in for the host's OpenSSH client: it reports the askpass
failure unless git invoked it with `BatchMode=yes`, then the host-key failure
that both engines print. `expected.out` is `bin/krikri-capture-case`'s capture
from ansible-core 2.21.6.
