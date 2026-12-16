# #2947 - Implicit Gathering Facts ignored the play's become setting

- Issue: https://github.com/weirdbricks/krikri/issues/2947
- Class: tier 1 behaviour (the implicit gather runs unescalated where
  real fails the host at `Gathering Facts`)

**What diverged.** Real applies the play's `become:`/`become_user:` to the
implicit `Gathering Facts` task, so on a controller whose sudo requires a
password the gather fails as sudo's premature-end become failure (rc 2,
`failed=1`). Krikri hard-coded the implicit gather with no escalation and
reported `ok: [testhost]`, progressing as the login user (rc 0, `ok=1`).

**Fixture.** The issue's repro playbook and a local inventory. A play
`become_user:` (e.g. `postgres`) reaches the same escalation path.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
