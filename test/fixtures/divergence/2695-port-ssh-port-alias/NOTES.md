# #2695 - ansible_ssh_port outranks ansible_port (and the `port:` keyword)

- Issue: https://github.com/weirdbricks/krikri/issues/2695
- Confirmed against ansible-core 2.21.6

## What diverged

The ssh plugin's `port` vars list is `[ansible_port, ansible_ssh_port]`
and the config manager keeps the LAST entry found, so with both defined
the deprecated `ansible_ssh_port` wins - over `ansible_port` AND over the
`port:` keyword (vars before keyword). The stand-in ssh prints the dialed
port (see the sibling `2695-port-keyword` case): 2202/2203/2201 in the
inventory/play must dial 2203.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2695-port-ssh-port-alias`.
