Issue: https://github.com/weirdbricks/krikri/issues/3999

The unreachable msg's pipelined "Data could not be sent to remote host
"<host>"" lead named the inventory hostname (`web1`) instead of the
connection address: `Host#connection_host` only checked `ansible_host`,
missing the deprecated `ansible_ssh_host` alias that ansible-core's ssh
plugin resolves first (`remote_addr=('ansible_ssh_host', 'ansible_host')`).
Real 2.21.6 embeds `127.0.0.1`.

The task pins `ansible_ssh_host=127.0.0.1` over port 1, which ssh refuses
immediately, so no real host is needed. `ansible_pipelining: true` puts
the connection host into the msg (the plain "Failed to connect to the
host via ssh" lead carries no host name).
