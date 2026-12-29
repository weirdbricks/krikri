# #3616 - non-mapping host_vars scalar silently ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: group_vars/host_vars loading

**What diverged.** A scalar `host_vars/w1.yml` was silently ignored instead of
failing the host's var load like real (`[ERROR]: Could not process '<path>':
failed to combine variables, expected dicts but got a 'dict' and a
'_AnsibleTaggedStr'.`, exit 4 after the PLAY banner). Non-mapping roots are
now fatal errors recorded per affected host.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
