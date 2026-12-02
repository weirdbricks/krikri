# 2213 - codethinklabs.buildbox_casd: `vars` read in a short-circuited `when:`

- Issue: https://github.com/weirdbricks/krikri/issues/2213
- Role: `codethinklabs.buildbox_casd` (rocky), round `round29936777`
- Evidence: `logs___1796203491/codethinklabs_buildbox_casd/compare_cold.diff`

## What diverged

The role's first task validates that no certificate content is given
without a certificate directory:

```yaml
- name: Validate configuration
  ansible.builtin.fail:
    msg: key/certificate content is provided but certificate directory is not defined
  when: not casd_proxy_certdir and vars[item]
  with_items:
    - casd_proxy_cas_server_cert
    ...
```

`casd_proxy_certdir` defaults to `/srv/buildbox_casd/certs`, so the clause's
first operand is always false and `vars[item]` is never evaluated - every
item skips. ansible-core still prints the internal-`vars`-dict deprecation
for the clause, because jinja2 resolves every name the expression's frame
loads (one `resolve('vars')` per frame) before any operator runs, and
ansible tags the `vars` dict itself, so the tagged read fires regardless of
short-circuiting. krikri resolved names lazily and printed nothing, leaving
the whole 535-byte block (plus the one-time disable hint) missing after the
PLAY RECAP.

Live-verified against 2.21.6: the same clause with an always-false first
operand warns at the `when:` value token, while
`when: false and undefined_thing` still skips silently.

## Case

`playbook.yml` is the role's own task verbatim, over the role's defaults for
the values it reads (the role's remaining tasks create directories and run
docker, which need a real host and are not part of this divergence).
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
