# #3887 - ansible.utils filter family drops value=/arg= keywords and extra positionals

- Issue: https://github.com/weirdbricks/krikri/issues/3887
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.

**What diverged.** Every `ansible.utils.*` filter registration passed the
piped value directly and ignored `value=`/`arg=`, so the keyword was silently
accepted by argspec validation but never replaced the piped value; extra
positional arguments were dropped instead of binding the next option name.
The real plugins build `data = dict(zip(keys, args[1:])); data.update(kwargs)`
(with `pass_environment`'s environment as args[0], so args[1] is the piped
value) and argspec-validate the result, so `ipaddr(value='8.8.8.8')` returns
'8.8.8.8', `ip4_hex(arg='8.8.8.8')` returns '08080808', and
`ipaddr('address','extra')` binds `extra` to `version` and fails the int
conversion in the validator.

**Fix.** `IpAddrCore.POSITIONAL_KEYS` carries each plugin's `keys` list;
`IpAddrCore.bind_options` mirrors the zip/update binding and
`IpAddrCore.validate_bound_options` performs the argspec integer conversion
with the validator's Python list error wording. Both the krikri-jinja
registrations and the FilterEngine family branch use them.

**Fixture.** The issue's minimal playbook verbatim. It reuses #3798's shipped
ansible.utils 6.0.0 tree (`envcoll/`), `ansible.cfg` and `env.txt`; its
`expected.out` is captured from pinned ansible-core 2.21.6 with
`bin/krikri-capture-case`.
