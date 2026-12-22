# #3220 - a skipped task's no_log emits a false bool deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/3220
- Role: ivansible.srv_dante
- Class: output gap (extra deprecation line on stderr)

**What diverged.** The role's `open/block dante port in ufw` task is skipped
(`lin_firewall` is `ferm`), and carries `no_log: "{{ hide_secrets |bool }}"`
where `hide_secrets` is the role default `true`. Real ansible templates that
keyword with the host's real vars (bool(True), no warning). Krikri's
skipped-result callback-export probe (`skipped_result_callback_dropped?` in
`perform_skip`) rendered the no_log template against the minimal fallback vars
that hold only `ansible_check_mode`; `hide_secrets` was absent there and the
`bool` filter coerced it as `None (NoneType)`, emitting a spurious
`[DEPRECATION WARNING]: The bool filter coerced invalid value None (NoneType)
to False` after the play.

**Why.** `perform_skip` now hands the skip path's real vars context to
`skipped_result_callback_dropped?`, so the omit probe sees the same variable
values as real ansible's keyword templating.

**Fixture.** The role's two firewall tasks adapted to localhost: the skipped
ufw task is verbatim, and the ferm task's missing-config failure is expressed
with `ansible.builtin.fail` so no real firewall state is touched.
