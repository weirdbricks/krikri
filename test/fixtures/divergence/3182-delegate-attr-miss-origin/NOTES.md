# #3182 - delegate_to: attribute-miss cause Origin points at the delegate_to: token instead of the defining role default

- Issue: https://github.com/weirdbricks/krikri/issues/3182
- Role: `jumperfly.ssl_cert` (rocky host, round `logs___1797903518`)
- Class: check-mode output gap (wrong `Origin:` on the caused-by stanza)

## What diverged

The role's `ssl_cert_ca_delegate` default is
`"{{ groups['ca_nodes'][0] }}"`, and no `ca_nodes` group exists, so
templating the task's `delegate_to: "{{ ssl_cert_ca_delegate }}"` fails
with `object of type 'dict' has no attribute 'ca_nodes'`. Real ansible
points the caused-by `Origin:` at the role default's value token
(`defaults/main.yml:34:23`); krikri only scanned undefined-name messages
in its delegate error chain and left the Origin at the `delegate_to:`
token (`tasks/ca-delegate.yml:5:18`).

## What this case pins

The role's failing task copied verbatim, run against localhost, under
`--check` (flags.txt). `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
