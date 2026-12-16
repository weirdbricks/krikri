# #2475 - CSCfi.389-ds: a free-form args string's deprecation Origin is the scalar, not the reading param

- Issue: https://github.com/weirdbricks/krikri/issues/2475
- Role: `CSCfi.389-ds` (ubuntu, round round29946937)
- Class: output gap - the `Origin:` line of the INJECT_FACTS_AS_VARS
  deprecation block inside the PLAY RECAP

**What diverged.** The role's first task calls lineinfile in its
free-form key=value form and reads the deprecated top-level
`ansible_default_ipv4` fact twice inside that one args string:

```yaml
- lineinfile: dest=/etc/hosts regexp="^{{ ansible_default_ipv4.address }}" line="{{ ansible_default_ipv4.address }} {{ dirsrv_fqdn }} {{ dirsrv_hostname }}"
```

Real templates the whole args string as ONE YAML scalar, so both reads
share that scalar's own start mark - `tasks/main.yml:7:15`, the `dest=`
that opens the value. Krikri pinned each read at the `<key>=` token of
the param that spelled it and reported `7:76`, the `line=` token.

**Fix.** `ResultDisplay.free_form_key_token` (the fallback origin
`param_value_origin` uses when no `<key>:` line holds the rendered text)
now returns the directive's args-scalar start column instead of the
`<key>=` token's. The two positions coincide for every earlier case,
which all read the FIRST param (`fail: msg=`, `debug: msg=`, `apt:
name=`), so those keep their columns.

**Fixture.** The failing task is kept verbatim except that `dest=` points
into the case's scratch copy rather than at `/etc/hosts` (a case may not
touch the machine), which makes lineinfile fail its
destination-does-not-exist error identically on both engines, and the
role's two other interpolated vars are pinned to literals (the role
defaults template them from `ansible_fqdn`, another deprecated read that
would add blocks of its own). `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.

`fakebin/ip` (reached through `env.txt`'s PATH) supplies the host's IPv4 default
route, so the case does not depend on the replay machine's network (issue #2952).
