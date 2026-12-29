# #3617 - ssh ConnectTimeout ignored the connection timeout option

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: ssh option precedence/wording

**What diverged.** ansible-core 2.21.6 resolves the ssh plugin's `timeout`
option from `ansible_timeout`/`ansible_ssh_timeout` (and `-T`,
`ANSIBLE_TIMEOUT`, `[defaults] timeout`), passing it as
`-o ConnectTimeout=<n>`. krikri only honoured the CLI `-T` value (default
10), so a task-level timeout variable never reached ssh. The stub
`dump-ssh` prints the `ConnectTimeout=` argv it received on stderr; real
ansible reports 7, krikri reported 10.

**Fix.** `ConnectionSettings#timeout` resolves the full ladder and every
ssh/scp/rsync argv builder threads it into `ConnectTimeout`.
