# Issue #3871

- Issue: https://github.com/weirdbricks/krikri/issues/3871
- Diverged: a symbolic file mode written without an explicit user list (`+x`,
  `-w`, `=rw`) is accepted by real ansible-core 2.21.6 (its
  `_symbolic_mode_to_octal` keeps the empty leading section and treats it as
  the implicit all-users scope with the process umask), while krikri rejected
  it as `bad symbolic permission for mode: +x`.
- Why: `FileAttrs.invalid_symbolic_clause` split on the operators with
  `remove_empty: true`, discarding the empty leading user section, so `+x`
  was parsed as users `x` with no permissions. The same copy existed in
  `openssl_privatekey` and `unarchive`.
- Fix: keep the empty leading split section, matching real's USERS_RE check
  where an empty user list means `ugo`.
- Reproduced with `assemble` (which goes through the shared FileAttrs
  validator) and confirmed against real ansible-core 2.21.6.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
