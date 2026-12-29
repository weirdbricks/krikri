# #3620 - validate_argspec is a reserved variable name in ansible-core 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/3620

**What diverged.** `PlaybookParser::RESERVED_VAR_NAMES` was copied from
ansible-core 2.19.11's `get_reserved_names()`. 2.21's
`ansible.vars.reserved.get_reserved_names()` also includes
`validate_argspec`, so real 2.21.6 warns at load for `vars:
validate_argspec: 1` while krikri stayed silent.

**Fixture.** A minimal play whose only surface is that load-time warning.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
