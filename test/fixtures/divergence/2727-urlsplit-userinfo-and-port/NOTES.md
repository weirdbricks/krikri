# #2727 - urlsplit dropped the userinfo from netloc and stringified the port

- Issue: https://github.com/weirdbricks/krikri/issues/2727
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

krikri rebuilt `netloc` from `URI#host`/`URI#port`, so `user:pass@` was lost;
`port` was a string instead of an int (or `null`); absent `hostname`/
`username`/`password`/`port` were `""` instead of `null`; the IPv6 `hostname`
kept its brackets; the dict came back in insertion order instead of
`dir()`-sorted order; and an unknown component silently returned `""` where
real fails `urlsplit: unknown URL component: <name>`.

## Case

One playbook covers the task-argument shape (`debug`/`set_fact`) and the `.j2`
template shape, with the unknown-component failure ignored.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2727-urlsplit-userinfo-and-port`,
never from krikri's own output.
